import Foundation

// 文字起こしと要約の進み具合（FR-22）。
// 実際の値が分かるのは、オンデバイスで文字にし終えた位置・クラウドの送信量・分けて送る要約の回数だけ。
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

    /// WhisperKitが一度に処理する音声の長さ。
    private static let windowSeconds = 30.0

    let startedAt: Date
    let durationSeconds: Double
    /// 過去の実測から出した全体の時間（NF-08）。初めてのときはnil。
    let expectedSeconds: Double?
    /// 2件を同時に処理すると、WhisperKitの値が混ざって使えない。
    var isMeasurable = true
    private var wasInterrupted = false
    // 速さは、処理を終えた区間だけで測る。区間の途中は進み方にむらがある。
    private var first: Sample?
    private var latest: Sample?
    // 今の区間の始まりと、その中で文字にし終えた秒数。
    private var windowStart = 0.0
    private var secondsInWindow = 0.0
    // 届いた値のうち、いちばん進んだ位置。
    private var position = 0.0
    private var movedAt: Date?
    /// 間を埋めて進めすぎても、表示を戻さないための下限。
    private var floor = 0.0

    init(startedAt: Date, durationSeconds: Double, expectedSeconds: Double?) {
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.expectedSeconds = expectedSeconds
    }

    /// 約30秒の区間を終えるたびに進む値。
    mutating func observe(_ fraction: Double, at date: Date) {
        guard fraction > (latest?.fraction ?? 0) else { return }
        move(to: fraction, at: date)
        latest = Sample(date: date, fraction: min(fraction, 1))
        if first == nil { first = latest }
    }

    /// 区間の途中で、何秒目まで文字にしたか。
    mutating func observeWindow(from start: Double, seconds: Double, at date: Date) {
        // 前の区間の最後の知らせが遅れて届くと、次の区間を30秒近く進めたように見える。
        let isLate = start != windowStart && secondsInWindow > 0 && seconds >= secondsInWindow
        windowStart = start
        secondsInWindow = seconds
        guard !isLate, seconds > 0, durationSeconds > 0 else { return }
        move(to: start + min(seconds, Self.windowSeconds) / durationSeconds, at: date)
    }

    /// 裏に回って止まっていた時間を、速さの計算と間を埋める計算に入れない。
    mutating func interrupt(at date: Date) {
        floor = fraction(at: date)
        movedAt = nil
        wasInterrupted = true
        first = nil
    }

    func reading(at now: Date) -> ProgressReading? {
        guard isMeasurable else {
            guard let expectedSeconds, expectedSeconds > 0 else { return nil }
            return .waiting(kind: .onDevice, elapsed: now.timeIntervalSince(startedAt), expected: expectedSeconds, from: 0, stop: 0.95)
        }
        // 保存が終わるまでは100%にしない。
        let percent = min(Int((fraction(at: now) * 100 + 0.000_001).rounded(.down)), 99)
        return ProgressReading(kind: .onDevice, percent: percent, isEstimate: false, remainingSeconds: remaining(at: now),
                               isPreparing: position == 0)
    }

    private mutating func move(to fraction: Double, at date: Date) {
        floor = self.fraction(at: date)
        position = max(position, min(fraction, 1))
        movedAt = date
    }

    /// 値が届くまでの間は、この回の速さで進める。処理中の区間の終わりより先へは進めない。
    private func fraction(at now: Date) -> Double {
        guard let movedAt else { return floor }
        let windowEnd = max(windowStart, latest?.fraction ?? 0) + (durationSeconds > 0 ? Self.windowSeconds / durationSeconds : 0)
        let filled = position + max(now.timeIntervalSince(movedAt), 0) * fillingSpeed(movedAt)
        return min(max(floor, min(filled, max(windowEnd, position))), 1)
    }

    private var measuredSpeed: Double? {
        guard let first, let latest, latest.fraction > first.fraction else { return nil }
        let seconds = latest.date.timeIntervalSince(first.date)
        return seconds > 0 ? (latest.fraction - first.fraction) / seconds : nil
    }

    private func fillingSpeed(_ movedAt: Date) -> Double {
        if let measuredSpeed { return measuredSpeed }
        guard !wasInterrupted else { return 0 }
        if let expectedSeconds, expectedSeconds > 0 { return 1 / expectedSeconds }
        // 初めての回。準備の時間も含むため、実際より遅めになる。
        let elapsed = movedAt.timeIntervalSince(startedAt)
        return elapsed > 0 ? position / elapsed : 0
    }

    private func remaining(at now: Date) -> Double? {
        if let measuredSpeed { return (1 - fraction(at: now)) / measuredSpeed }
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
    /// 議事録だけ（FR-23）。この項目がない、前の版で保存した値も読めるようにする。
    let minutesOnly: Bool?
    private(set) var sentFraction = 0.0
    private(set) var sendingSince: Date?
    private(set) var sentAt: Date?
    /// 裏に回った回は、送信が終わった時刻が正確でないため、目安の学習に使わない。
    private(set) var wasInterrupted = false

    init(durationSeconds: Double, expectedWaitSeconds: Double, minutesOnly: Bool = false) {
        self.minutesOnly = minutesOnly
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
    private static let minutesKey = "minutesWaitRatios"
    private static let summaryKey = "summaryCallRatios"
    private static let maxSamples = 5
    var defaults = UserDefaults.standard

    // 仮の式。公式の値はない。クラウドは、画面で案内している「1〜2分」に1時間の録音で合わせた。
    private static func baseCloudWait(_ durationSeconds: Double) -> Double { 10 + max(durationSeconds, 0) * 0.03 }
    private static func baseSummaryCall(_ characters: Int) -> Double { 8 + Double(characters) / 3000 }

    // 議事録だけ（FR-23）は返事が短く、文字起こしと待ち時間が違うため、分けて覚える。
    func cloudWait(durationSeconds: Double, minutesOnly: Bool = false) -> Double {
        Self.baseCloudWait(durationSeconds) * ratio(minutesOnly ? Self.minutesKey : Self.cloudKey)
    }

    func summaryCall(characters: Int) -> Double {
        Self.baseSummaryCall(characters) * ratio(Self.summaryKey)
    }

    func recordCloudWait(_ seconds: Double, durationSeconds: Double, minutesOnly: Bool = false) {
        record(seconds / Self.baseCloudWait(durationSeconds), key: minutesOnly ? Self.minutesKey : Self.cloudKey)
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

// MARK: - クラウドへの切り替えの確認（FR-04）

enum CloudSwitchText {
    static func message(cost: String, autoSummarize: Bool) -> String {
        "録音の音声データをGoogleのサーバーに送信し、最初から文字起こしします。費用は\(cost)"
            + (autoSummarize ? "＋要約" : "") + "です。ここまでの結果は使いません。"
    }
}

// MARK: - 議事録だけの作り直しの確認（FR-23）

enum MinutesText {
    static func remakeMessage(cost: String) -> String {
        "今の要約は置き換わります。録音の音声データをもう一度Googleのサーバーに送信します。費用は\(cost)です。"
    }
}
