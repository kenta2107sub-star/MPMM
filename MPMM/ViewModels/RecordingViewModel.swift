import SwiftUI
import CoreData
import ActivityKit
import Combine
import UIKit

@MainActor
class RecordingViewModel: ObservableObject {
    @Published var elapsedSeconds: Int = 0
    @Published var isRecording: Bool = false
    @Published var isPaused: Bool = false
    // FR-01：直近の音量。右端が最新で、左へ流れる。
    static let levelCount = 48
    @Published var waveformLevels: [Float] = Array(repeating: 0, count: levelCount)
    @Published var error: RecordingViewError? = nil
    @Published var shouldShowMethodSheet: Bool = false
    // FR-19：Live Activityの停止ボタンなど、SCR-03の停止ボタンを経由しない外部要因で録音が終了した際に
    // trueへトグルする。Viewはこれを検知して画面を閉じる（自力では閉じる手段がなくなるため必須）
    @Published var shouldDismissAfterExternalStop: Bool = false
    private(set) var pendingRecordingId: UUID?
    private(set) var pendingDuration: Double = 0

    private let recorderService: AudioRecorderService
    private var currentRecording: Recording?
    private var recordingContext: NSManagedObjectContext?
    private var elapsedTimer: Timer?
    private var waveTimer: Timer?
    private var currentActivity: Activity<RecordingActivityAttributes>?
    private var activityEnding: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    // アプリ内の経過時間表示とLive Activityの経過時間表示を同じ基準時刻から計算するための共有状態。
    // 別々にカウントすると、アプリ内は1秒ごとの整数加算・Live Activityは連続計算という方式の違いにより
    // 最大1秒程度のズレが生じるため、両方がこの値を参照するように統一する
    private var recordingEffectiveStartDate = Date()
    private var pausedElapsedSeconds: Double = 0

    // FR-19：Live Activityの一時停止/再開・停止ボタンはAudioRecorderService.sharedを直接操作するため、
    // その変化をここで購読してアプリ内の状態（タイマー・UI）にも反映させる
    init(recorderService: AudioRecorderService? = nil) {
        let recorderService = recorderService ?? .shared
        self.recorderService = recorderService

        recorderService.$isPaused
            .receive(on: DispatchQueue.main)
            .sink { [weak self] paused in
                self?.reconcilePausedState(paused)
            }
            .store(in: &cancellables)

        recorderService.$isRecording
            .receive(on: DispatchQueue.main)
            .sink { [weak self] recording in
                self?.reconcileRecordingStopped(recording)
            }
            .store(in: &cancellables)

        recorderService.$interruptedRecordingId
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in await self?.finishInterruptedRecording() }
            }
            .store(in: &cancellables)
    }

    // MARK: - 録音開始（FR-01）
    func startRecording(context: NSManagedObjectContext) async {
        let permitted = await recorderService.requestPermission()
        guard permitted else {
            error = .permissionDenied
            return
        }
        do {
            recordingContext = context
            currentRecording = try await recorderService.startRecording(context: context)
            isRecording = true
            recordingEffectiveStartDate = Date()
            pausedElapsedSeconds = 0
            startTimers()
            startLiveActivity()
            // 録音の行を作っている間に中断されると、購読側はcurrentRecordingが無く処理できない。
            await finishInterruptedRecording()
        } catch {
            self.error = .startFailed(error)
        }
    }

    // MARK: - 録音停止（FR-02）
    // 戻り値: 方式選択シート（FR-16）を表示すべきかどうか。呼び出し元はfalseの場合のみ即座にdismissしてよい
    @discardableResult
    func stopRecording(context: NSManagedObjectContext, presentMethodChoice: Bool = true) async -> Bool {
        guard let recording = currentRecording,
              let recordingId = recording.id,
              recorderService.currentRecordingId == recordingId else { return false }

        stopTimers()
        isRecording = false
        isPaused = false

        guard let (fileURL, duration) = await recorderService.stopRecording(recordingId: recordingId) else { return false }
        endLiveActivity()
        if duration <= 0 {
            await context.perform {
                guard recording.statusEnum == .recording, recording.filePath == fileURL.path else { return }
                try? FileManager.default.removeItem(at: fileURL)
                context.delete(recording)
                try? context.save()
            }
            error = .durationZero
            return false
        }

        await context.perform {
            recording.duration = duration
            recording.status = RecordingStatus.idle.rawValue
            try? context.save()
        }

        let autoTranscribe = UserDefaults.standard.object(forKey: "autoTranscribe") as? Bool ?? true
        guard autoTranscribe, presentMethodChoice else { return false }

        pendingRecordingId = recordingId
        pendingDuration = duration
        shouldShowMethodSheet = true
        return true
    }

    // MARK: - 着信などによる録音の中断（FR-02 エラー②）
    // 割り込みでOSが録音ファイルを閉じるため、再開せずにそこまでを保存する。
    private func finishInterruptedRecording() async {
        guard isRecording, let context = recordingContext,
              let recordingId = currentRecording?.id,
              recorderService.interruptedRecordingId == recordingId,
              recorderService.currentRecordingId == recordingId else { return }

        // 音声が止まるとアプリはすぐ休止され得る。
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "MPMM.interruptedRecording") {
            UIApplication.shared.endBackgroundTask(bgTask)
        }
        defer { UIApplication.shared.endBackgroundTask(bgTask) }

        await stopRecording(context: context, presentMethodChoice: false)
        // 0秒の録音は削除済みで、エラー①が入っている。
        if error == nil { error = .interrupted }
        await activityEnding?.value
    }

    // MARK: - 選択した方式でバックグラウンド実行（FR-16の選択結果）
    func startBackgroundTranscription(method: TranscriptionMethod, context: NSManagedObjectContext) {
        guard let recordingId = pendingRecordingId else { return }
        Task {
            do {
                switch method {
                case .onDevice:
                    try await TranscriptionService.shared.transcribe(recordingId: recordingId, context: context)
                    let autoSummarize = UserDefaults.standard.object(forKey: "autoSummarize") as? Bool ?? true
                    if autoSummarize {
                        try await SummarizationService.shared.summarize(recordingId: recordingId, context: context)
                    }
                case .cloud:
                    // 要約への連鎖はCloudTranscriptionService.handleSuccess内で判定する（FR-18参照）。
                    // アプリがアクティブな場合はそこで連鎖実行され、そうでない場合はアプリが前面に戻ったときのFR-18に委ねられる
                    try await CloudTranscriptionService.shared.transcribe(recordingId: recordingId, context: context)
                case .minutesOnly:
                    try await CloudTranscriptionService.shared.transcribe(recordingId: recordingId, context: context, minutesOnly: true)
                }
            } catch {
                print("[Background Processing Error]: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - 録音一時停止（FR-13）
    // 実際の状態反映（タイマー停止・UI更新）はreconcilePausedState経由で行う。
    // Live Activityからの一時停止操作と同じ経路に統一することで、操作元によらず一貫した挙動にする
    func pauseRecording() {
        guard let recordingId = currentRecording?.id else { return }
        recorderService.pauseRecording(recordingId: recordingId)
    }

    // MARK: - 録音再開（FR-13）
    func resumeRecording() {
        guard let recordingId = currentRecording?.id else { return }
        recorderService.resumeRecording(recordingId: recordingId)
    }

    // MARK: - 録音キャンセル
    func cancelRecording(context: NSManagedObjectContext) async {
        guard let recording = currentRecording,
              let recordingId = recording.id,
              recorderService.currentRecordingId == recordingId else { return }

        stopTimers()
        isRecording = false
        isPaused = false
        guard let (fileURL, _) = await recorderService.stopRecording(recordingId: recordingId) else { return }
        endLiveActivity()

        await context.perform {
            guard recording.statusEnum == .recording, recording.filePath == fileURL.path else { return }
            try? FileManager.default.removeItem(at: fileURL)
            context.delete(recording)
            try? context.save()
        }
        currentRecording = nil
    }

    func currentRecordingId() -> UUID? { currentRecording?.id }

    // MARK: - 停止直後の名前（FR-14）
    func namePendingRecording(_ name: String, context: NSManagedObjectContext) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let currentRecording, currentRecording.id == pendingRecordingId else { return }
        currentRecording.title = trimmed
        try? context.save()
    }

    /// 最近付けた名前。定例や1on1を1回押すだけで付けられるようにする。
    static func recentNames(context: NSManagedObjectContext, limit: Int = 3) -> [String] {
        let request = NSFetchRequest<Recording>(entityName: "Recording")
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        request.fetchLimit = 40
        var names: [String] = []
        for recording in (try? context.fetch(request)) ?? [] where !recording.isUntitled {
            guard let title = recording.title, !names.contains(title) else { continue }
            names.append(title)
            if names.count == limit { break }
        }
        return names
    }

    var formattedElapsed: String {
        let h = elapsedSeconds / 3600
        let m = (elapsedSeconds % 3600) / 60
        let s = elapsedSeconds % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    // MARK: - タイマー
    private func startTimers() {
        startElapsedTimer()
        waveTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.appendLevel() }
        }
    }

    func appendLevel() {
        // FR-13：一時停止中は波形を止める。
        guard isRecording, !isPaused else { return }
        waveformLevels = waveformLevels.dropFirst() + [Self.waveLevel(recorderService.currentAveragePower())]
    }

    // 静かな部屋の雑音（-45dB以下）は0にし、声が入っているかを見分けられるようにする。
    static func waveLevel(_ level: Float) -> Float { max(0, (level - 0.25) / 0.75) }

    private func stopTimers() {
        elapsedTimer?.invalidate(); elapsedTimer = nil
        waveTimer?.invalidate(); waveTimer = nil
    }

    // recordingEffectiveStartDateからの経過時間を計算する。1秒ごとの加算ではなく毎回Dateから再計算することで、
    // Live Activity側の表示（同じrecordingEffectiveStartDateを参照）とズレないようにする
    private func startElapsedTimer() {
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.elapsedSeconds = Int(Date().timeIntervalSince(self.recordingEffectiveStartDate))
            }
        }
    }

    // MARK: - Live Activity / 外部操作との状態同期（FR-19）
    // AudioRecorderService.sharedの変化（アプリ内操作・Live Activityのボタン操作いずれも経由する）を
    // 検知し、アプリ内のタイマー・UI状態を追従させる
    private func reconcilePausedState(_ paused: Bool) {
        // recorderService.isRecordingも合わせて確認する。stopRecording()はisPaused→isRecordingの順に
        // falseへ変化させるため、これがないと停止処理の一部として発火したisPaused変化を「再開」と誤認識する
        guard isRecording, recorderService.isRecording, isPaused != paused else { return }
        isPaused = paused
        if paused {
            pausedElapsedSeconds = Date().timeIntervalSince(recordingEffectiveStartDate)
            elapsedSeconds = Int(pausedElapsedSeconds)
            elapsedTimer?.invalidate()
            elapsedTimer = nil
        } else {
            recordingEffectiveStartDate = Date().addingTimeInterval(-pausedElapsedSeconds)
            startElapsedTimer()
        }
        updateLiveActivity(isPaused: paused)
    }

    private func reconcileRecordingStopped(_ recording: Bool) {
        // Live Activityの停止ボタンなど、stopRecording(context:)を経由しない停止を検知する
        // 購読開始時の初期値（false）が録音開始後に遅れて届くことがあるため、今の状態も確認する
        guard isRecording, !recording, !recorderService.isRecording else { return }
        isRecording = false
        isPaused = false
        stopTimers()
        currentActivity = nil
        currentRecording = nil
        // SCR-03には他に画面を閉じる手段がないため、Viewに通知して閉じさせる
        shouldDismissAfterExternalStop = true
    }

    // MARK: - ライブアクティビティ（FR-19）
    // recordingEffectiveStartDate/pausedElapsedSecondsはアプリ内の経過時間表示と共有しており、
    // ここでは独自に計算せずそのまま渡す（ズレ防止）
    private func startLiveActivity() {
        guard let recordingId = currentRecording?.id else { return }
        let attributes = RecordingActivityAttributes(recordingId: recordingId.uuidString)
        let initialState = RecordingActivityAttributes.ContentState(
            effectiveStartDate: recordingEffectiveStartDate,
            pausedElapsedSeconds: pausedElapsedSeconds,
            isPaused: false
        )
        do {
            currentActivity = try Activity.request(attributes: attributes, content: .init(state: initialState, staleDate: nil))
        } catch {
            // FR-19 エラー①：Live Activity開始失敗は録音自体を止めない
            print("[LiveActivity Error]: \(error.localizedDescription)")
        }
    }

    private func updateLiveActivity(isPaused: Bool) {
        guard let activity = currentActivity else { return }
        Task {
            var state = activity.content.state
            state.effectiveStartDate = recordingEffectiveStartDate
            state.pausedElapsedSeconds = pausedElapsedSeconds
            state.isPaused = isPaused
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    private func endLiveActivity() {
        guard let activity = currentActivity else { return }
        currentActivity = nil
        activityEnding = Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    // 録音中にアプリが終了すると、前回のLive Activityだけがロック画面で経過時間を進め続ける。起動時に片付ける。
    static func endOrphanedLiveActivities() async {
        for activity in Activity<RecordingActivityAttributes>.activities
        where activity.attributes.recordingId != AudioRecorderService.shared.currentRecordingId?.uuidString {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    // MARK: - ライブアクティビティからの停止（FR-19・StopRecordingIntent経由）
    // RecordingViewModelのインスタンスが生存していない状態（アプリがバックグラウンド起動された場合等）
    // でも呼び出せるよう、Core Dataからrecordingを直接取得して処理するstaticメソッドとして実装する。
    // 方式選択シートは表示せず、"idle"状態で保存するのみ（ロック画面上ではシートを出せないため）
    static func stopRecordingFromLiveActivity(recordingId: UUID, context: NSManagedObjectContext) async {
        guard let (fileURL, duration) = await AudioRecorderService.shared.stopRecording(recordingId: recordingId) else { return }
        await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "id == %@ AND status == %@ AND filePath == %@",
                                        recordingId as CVarArg, RecordingStatus.recording.rawValue, fileURL.path)
            req.fetchLimit = 1
            guard let recording = try? context.fetch(req).first else { return }
            if duration <= 0 {
                try? FileManager.default.removeItem(at: fileURL)
                context.delete(recording)
            } else {
                recording.duration = duration
                recording.status = RecordingStatus.idle.rawValue
            }
            try? context.save()
        }
    }
}

// MARK: - エラー型

enum RecordingViewError: LocalizedError, Equatable {
    case permissionDenied
    case startFailed(Error)
    case stopFailed(Error)
    case durationZero
    case interrupted

    static func == (lhs: RecordingViewError, rhs: RecordingViewError) -> Bool {
        switch (lhs, rhs) {
        case (.permissionDenied, .permissionDenied): return true
        case (.durationZero, .durationZero): return true
        case (.interrupted, .interrupted): return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "マイクの使用が許可されていません"
        case .startFailed: return "録音の開始に失敗しました"
        case .stopFailed: return "録音の停止に失敗しました"
        case .durationZero: return "録音データがありません"
        case .interrupted: return "録音が中断されました"
        }
    }
}
