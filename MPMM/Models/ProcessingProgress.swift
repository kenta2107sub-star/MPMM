import Foundation

// 文字起こしと要約の進み具合（FR-22）。
// 実際の値が分かるのは、オンデバイスの処理済みの長さ・クラウドの送信量・分けて送る要約の回数だけ。
// Geminiの返事は最後に1回で届くため、待つ間は過去にかかった時間から目安を出す。

// MARK: - 画面に出す値

struct ProgressReading: Equatable {
    enum Kind { case onDevice, cloud, summary }

    let kind: Kind
    let percent: Int
    /// 過去の時間から出した目安。「約」を付ける。
    let isEstimate: Bool
    var remainingSeconds: Double? = nil
    var isLate = false
    /// オンデバイスで、最初の値がまだ届いていない。
    var isPreparing = false

    var percentText: String { (isEstimate ? "約" : "") + "\(percent)%" }

    var remainingText: String {
        let rest = "残り" + (isEstimate ? "約" : "") + "\(100 - percent)%"
        if isLate { return rest + "・予想より時間がかかっています" }
        guard let remainingSeconds else { return rest }
        return rest + "・" + Self.timeText(remainingSeconds)
    }

    var note: String {
        switch kind {
        case .onDevice:
            return (isPreparing ? "音声認識の準備をしています。" : "") + "終わるまでアプリを開いたままにしてください。"
        case .cloud: return "ほかのアプリを使っていても続きます。"
        case .summary: return "終わると、ここに表示されます。"
        }
    }

    static func timeText(_ seconds: Double) -> String {
        guard seconds > 60 else { return "あと1分以内" }
        let minutes = Int((seconds / 60).rounded(.up)), hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "あと約\(minutes)分" }
        return "あと約\(hours)時間" + (rest > 0 ? "\(rest)分" : "")
    }

    /// 返事を待つ間の目安。予想の時間を過ぎたら、stopで止めて待つ。
    fileprivate static func waiting(
        kind: Kind, elapsed: Double, expected: Double, from start: Double, stop: Double, afterwards: Double = 0
    ) -> ProgressReading {
        let ratio = min(max(elapsed / expected, 0), 1)
        // 0.95 × 100 が94.99…になるような計算の誤差で、1つ小さい数字にしない。
        let percent = Int(((start + (stop - start) * ratio) * 100 + 0.000_001).rounded(.down))
        return ProgressReading(kind: kind, percent: percent, isEstimate: true,
                               remainingSeconds: ratio < 1 ? expected - max(elapsed, 0) + afterwards : nil, isLate: ratio >= 1)
    }
}

// MARK: - オンデバイスの文字起こし

struct OnDeviceProgress: Equatable {
    private struct Sample: Equatable {
        let date: Date
        let fraction: Double
    }

    let startedAt: Date
    /// 過去の実測から出した全体の時間（NF-08）。初めてのときはnil。
    let expectedSeconds: Double?
    /// 2件を同時に処理すると、WhisperKitの値が混ざって使えない。
    var isMeasurable = true
    private var wasInterrupted = false
    private var first: Sample?
    private var latest: Sample?

    init(startedAt: Date, expectedSeconds: Double?) {
        self.startedAt = startedAt
        self.expectedSeconds = expectedSeconds
    }

    /// WhisperKitは、約30秒分の音声を終えるたびに値を進める。
    mutating func observe(_ fraction: Double, at date: Date) {
        guard fraction > (latest?.fraction ?? 0) else { return }
        latest = Sample(date: date, fraction: min(fraction, 1))
        if first == nil { first = latest }
    }

    /// 裏に回って止まっていた時間を、速さの計算に入れない。
    mutating func interrupt() {
        wasInterrupted = true
        first = nil
    }

    func reading(at now: Date) -> ProgressReading? {
        guard isMeasurable else {
            guard let expectedSeconds, expectedSeconds > 0 else { return nil }
            return .waiting(kind: .onDevice, elapsed: now.timeIntervalSince(startedAt), expected: expectedSeconds, from: 0, stop: 0.95)
        }
        // 保存が終わるまでは100%にしない。
        let percent = min(Int((latest?.fraction ?? 0) * 100), 99)
        return ProgressReading(kind: .onDevice, percent: percent, isEstimate: false, remainingSeconds: remaining(at: now),
                               isPreparing: latest == nil)
    }

    private func remaining(at now: Date) -> Double? {
        if let first, let latest, latest.fraction > first.fraction {
            let wholeSeconds = latest.date.timeIntervalSince(first.date) / (latest.fraction - first.fraction)
            return wholeSeconds * (1 - latest.fraction)
        }
        guard !wasInterrupted, let expectedSeconds else { return nil }
        let rest = expectedSeconds - now.timeIntervalSince(startedAt)
        return rest > 0 ? rest : nil
    }
}

// MARK: - クラウドの文字起こし

/// 送信はアプリが終了しても続くため、保存して次の起動でも使う。
struct CloudProgress: Codable, Equatable {
    /// 送信が終わった時点の割合。残りは返事を待つ時間に当てる。
    private static let sentShare = 0.3

    let durationSeconds: Double
    let expectedWaitSeconds: Double
    private(set) var sentFraction = 0.0
    private(set) var sendingSince: Date?
    private(set) var sentAt: Date?
    /// 裏に回った回は、送信が終わった時刻が正確でないため、目安の学習に使わない。
    private(set) var wasInterrupted = false

    init(durationSeconds: Double, expectedWaitSeconds: Double) {
        self.durationSeconds = durationSeconds
        self.expectedWaitSeconds = expectedWaitSeconds
    }

    mutating func observe(sentBytes: Int64, expectedBytes: Int64, at date: Date) {
        guard expectedBytes > 0, sentAt == nil else { return }
        if sendingSince == nil { sendingSince = date }
        sentFraction = max(sentFraction, min(Double(sentBytes) / Double(expectedBytes), 1))
        if sentFraction == 1 { sentAt = date }
    }

    mutating func interrupt() { wasInterrupted = true }

    func reading(at now: Date) -> ProgressReading {
        if let sentAt {
            return .waiting(kind: .cloud, elapsed: now.timeIntervalSince(sentAt), expected: expectedWaitSeconds,
                            from: Self.sentShare, stop: 0.95)
        }
        var remaining: Double?
        // 送り始めは速さが安定せず、残り時間が大きく外れる。
        if let sendingSince, sentFraction >= 0.05 {
            remaining = now.timeIntervalSince(sendingSince) / sentFraction * (1 - sentFraction) + expectedWaitSeconds
        }
        return ProgressReading(kind: .cloud, percent: Int(sentFraction * Self.sentShare * 100), isEstimate: true,
                               remainingSeconds: remaining)
    }
}

// MARK: - 要約

struct SummaryProgress: Equatable {
    let calls: Int
    let charactersPerCall: Int
    let expectedCallSeconds: Double
    private(set) var finishedCalls = 0
    private(set) var callStartedAt: Date
    private(set) var wasInterrupted = false

    init(calls: Int, charactersPerCall: Int, expectedCallSeconds: Double, startedAt: Date) {
        self.calls = max(calls, 1)
        self.charactersPerCall = charactersPerCall
        self.expectedCallSeconds = expectedCallSeconds
        callStartedAt = startedAt
    }

    mutating func finishCall(at date: Date) {
        finishedCalls += 1
        callStartedAt = date
    }

    mutating func interrupt() { wasInterrupted = true }

    func reading(at now: Date) -> ProgressReading {
        let total = Double(calls)
        // 最後の返事を保存している間は、99%で待つ。
        guard finishedCalls < calls else { return ProgressReading(kind: .summary, percent: 99, isEstimate: true) }
        let done = Double(finishedCalls)
        return .waiting(kind: .summary, elapsed: now.timeIntervalSince(callStartedAt), expected: expectedCallSeconds,
                        from: done / total, stop: (done + 0.95) / total, afterwards: (total - done - 1) * expectedCallSeconds)
    }
}

// MARK: - 返事を待つ時間の目安

/// 最初は仮の式で出し、実際の時間との比（直近5回の平均）で直していく。
struct ProgressEstimates {
    private static let cloudKey = "cloudWaitRatios"
    private static let summaryKey = "summaryCallRatios"
    private static let maxSamples = 5
    var defaults = UserDefaults.standard

    // 仮の式。公式の値はない。クラウドは、画面で案内している「1〜2分」に1時間の録音で合わせた。
    private static func baseCloudWait(_ durationSeconds: Double) -> Double { 10 + max(durationSeconds, 0) * 0.03 }
    private static func baseSummaryCall(_ characters: Int) -> Double { 8 + Double(characters) / 3000 }

    func cloudWait(durationSeconds: Double) -> Double {
        Self.baseCloudWait(durationSeconds) * ratio(Self.cloudKey)
    }

    func summaryCall(characters: Int) -> Double {
        Self.baseSummaryCall(characters) * ratio(Self.summaryKey)
    }

    func recordCloudWait(_ seconds: Double, durationSeconds: Double) {
        record(seconds / Self.baseCloudWait(durationSeconds), key: Self.cloudKey)
    }

    func recordSummaryCall(_ seconds: Double, characters: Int) {
        record(seconds / Self.baseSummaryCall(characters), key: Self.summaryKey)
    }

    private func samples(_ key: String) -> [Double] { defaults.array(forKey: key) as? [Double] ?? [] }

    private func ratio(_ key: String) -> Double {
        let samples = samples(key)
        return samples.isEmpty ? 1 : samples.reduce(0, +) / Double(samples.count)
    }

    private func record(_ ratio: Double, key: String) {
        // 1回だけの極端な値で、次の目安が使えなくなるのを防ぐ。
        defaults.set(Array((samples(key) + [min(max(ratio, 0.1), 10)]).suffix(Self.maxSamples)), forKey: key)
    }
}
