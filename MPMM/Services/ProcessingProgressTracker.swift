import Combine
import UIKit

// MARK: - 処理中の録音ごとの進み具合（FR-22）
//
// 文字起こしと要約の処理が値を渡し、SCR-01とSCR-02が1秒ごとに読む。
// 処理の成否には関わらない。値がない録音では、画面は%を出さない。

@MainActor
final class ProcessingProgressTracker: ObservableObject {
    static let shared = ProcessingProgressTracker()

    enum Run: Equatable {
        case onDevice(OnDeviceProgress)
        case cloud(CloudProgress)
        case summary(SummaryProgress)
    }

    private static let cloudRunsKey = "cloudProgressRuns"

    @Published private(set) var runs: [UUID: Run] = [:]
    private let defaults: UserDefaults
    private let now: () -> Date
    private var estimates: ProgressEstimates { .init(defaults: defaults) }
    private var cancellables = Set<AnyCancellable>()

    // 引数は、テストが本物の設定と時刻に触れないためのもの。
    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        restoreCloudRuns()
        // 裏にいる間は処理が止まり得る。行きと戻りの両方で印を付け、間の時間を速さに数えない。
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] _ in self?.interruptAll() }
                .store(in: &cancellables)
        }
    }

    func reading(for recordingId: UUID, status: RecordingStatus, at date: Date) -> ProgressReading? {
        switch (runs[recordingId], status) {
        case (.onDevice(let run), .transcribing): return run.reading(at: date)
        case (.cloud(let run), .transcribing), (.cloud(let run), .summarizing): return run.reading(at: date)
        case (.summary(let run), .summarizing): return run.reading(at: date)
        default: return nil
        }
    }

    func interruptAll() {
        for (id, run) in runs {
            switch run {
            case .onDevice(var progress): progress.interrupt(at: now()); runs[id] = .onDevice(progress)
            case .cloud(var progress): progress.interrupt(); runs[id] = .cloud(progress)
            case .summary(var progress): progress.interrupt(); runs[id] = .summary(progress)
            }
        }
        saveCloudRuns()
    }

    // MARK: - オンデバイス（FR-04）

    func isOnDevice(_ recordingId: UUID) -> Bool {
        if case .onDevice = runs[recordingId] { return true }
        return false
    }

    func startOnDevice(_ recordingId: UUID, durationSeconds: Double, expectedSeconds: Double?) {
        var progress = OnDeviceProgress(startedAt: now(), durationSeconds: durationSeconds, expectedSeconds: expectedSeconds)
        for (id, run) in runs where id != recordingId {
            guard case .onDevice(var other) = run else { continue }
            other.isMeasurable = false
            runs[id] = .onDevice(other)
            progress.isMeasurable = false
        }
        runs[recordingId] = .onDevice(progress)
    }

    func observeOnDevice(_ recordingId: UUID, fraction: Double) {
        guard case .onDevice(var progress) = runs[recordingId] else { return }
        progress.observe(fraction, at: now())
        update(recordingId, .onDevice(progress))
    }

    func observeOnDeviceWindow(_ recordingId: UUID, from start: Double, seconds: Double) {
        guard case .onDevice(var progress) = runs[recordingId] else { return }
        progress.observeWindow(from: start, seconds: seconds, at: now())
        update(recordingId, .onDevice(progress))
    }

    /// 文字起こしが終わるまで値を読み続ける。呼び出し元が、終わったら取り消す。
    /// WhisperKitは、前の文字起こしが途中で失敗すると同じ値に足していくため、始まりの値を引く。
    func watchOnDevice(_ recordingId: UUID, _ progress: Progress, startingAt start: Double) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                observeOnDevice(recordingId, fraction: progress.fractionCompleted - start)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func finishOnDevice(_ recordingId: UUID) {
        guard case .onDevice = runs[recordingId] else { return }
        runs[recordingId] = nil
    }

    // MARK: - クラウド（FR-17・FR-23）

    func startCloud(_ recordingId: UUID, durationSeconds: Double, minutesOnly: Bool = false) {
        runs[recordingId] = .cloud(CloudProgress(
            durationSeconds: durationSeconds,
            expectedWaitSeconds: estimates.cloudWait(durationSeconds: durationSeconds, minutesOnly: minutesOnly),
            minutesOnly: minutesOnly
        ))
        saveCloudRuns()
    }

    func observeCloud(_ recordingId: UUID, sentBytes: Int64, expectedBytes: Int64) {
        guard case .cloud(let before) = runs[recordingId] else { return }
        var progress = before
        progress.observe(sentBytes: sentBytes, expectedBytes: expectedBytes, at: now())
        // 送信中は細かく何度も届く。1%進むか、送信が終わったときだけ更新する。
        guard progress.sendingSince != before.sendingSince || progress.sentAt != before.sentAt
                || progress.sentFraction - before.sentFraction >= 0.01 else { return }
        runs[recordingId] = .cloud(progress)
        saveCloudRuns()
    }

    /// succeededは、最後まで返事を受け取れたとき。失敗や途中で切れた返事の時間は、目安に使わない。
    func finishCloud(_ recordingId: UUID, succeeded: Bool) {
        guard case .cloud(let progress) = runs[recordingId] else { return }
        if succeeded, !progress.wasInterrupted, let sentAt = progress.sentAt {
            estimates.recordCloudWait(
                now().timeIntervalSince(sentAt), durationSeconds: progress.durationSeconds, minutesOnly: progress.minutesOnly == true
            )
        }
        runs[recordingId] = nil
        saveCloudRuns()
    }

    /// 起動時に、もう送信が残っていない録音の分を消す。
    func dropCloudRuns(except activeIds: Set<UUID>) {
        for (id, run) in runs where !activeIds.contains(id) {
            if case .cloud = run { runs[id] = nil }
        }
        saveCloudRuns()
    }

    private func restoreCloudRuns() {
        guard let data = defaults.data(forKey: Self.cloudRunsKey),
              let saved = try? JSONDecoder().decode([UUID: CloudProgress].self, from: data) else { return }
        for (id, var progress) in saved {
            progress.interrupt()
            runs[id] = .cloud(progress)
        }
    }

    private func saveCloudRuns() {
        let cloudRuns = runs.compactMapValues { run -> CloudProgress? in
            if case .cloud(let progress) = run { return progress }
            return nil
        }
        if cloudRuns.isEmpty {
            defaults.removeObject(forKey: Self.cloudRunsKey)
        } else if let data = try? JSONEncoder().encode(cloudRuns) {
            defaults.set(data, forKey: Self.cloudRunsKey)
        }
    }

    // MARK: - 要約（FR-05）

    func startSummary(_ recordingId: UUID, characters: Int, calls: Int) {
        let perCall = characters / max(calls, 1)
        runs[recordingId] = .summary(SummaryProgress(
            calls: calls, charactersPerCall: perCall, expectedCallSeconds: estimates.summaryCall(characters: perCall), startedAt: now()
        ))
    }

    func finishSummaryCall(_ recordingId: UUID) {
        guard case .summary(var progress) = runs[recordingId] else { return }
        if !progress.wasInterrupted {
            estimates.recordSummaryCall(now().timeIntervalSince(progress.callStartedAt), characters: progress.charactersPerCall)
        }
        progress.finishCall(at: now())
        runs[recordingId] = .summary(progress)
    }

    func finishSummary(_ recordingId: UUID) {
        guard case .summary = runs[recordingId] else { return }
        runs[recordingId] = nil
    }

    // 同じ値では画面を作り直さない。
    private func update(_ recordingId: UUID, _ run: Run) {
        if runs[recordingId] != run { runs[recordingId] = run }
    }
}
