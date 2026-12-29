import Foundation

// MARK: - 文字起こし方式選択（FR-16）の推定時間・推定費用
//
// オンデバイスの処理速度は端末・音声内容に依存し公式な実測値が存在しないため、
// 実際の処理時間を計測して学習する（NF-08）。クラウドの費用は公開単価から概算する。

enum TranscriptionMethod {
    case onDevice
    case cloud
    /// 文字起こしを残さず、音声から議事録だけを作る（FR-23）。
    case minutesOnly
}

struct OnDeviceSample: Codable {
    let durationSeconds: Double
    let elapsedSeconds: Double
}

enum TranscriptionEstimator {
    private static let sampleKey = "onDeviceTranscriptionSamples"
    private static let maxSamples = 5

    // MARK: - 実測記録（TranscriptionService.transcribe() 完了時に呼ぶ）
    static func recordOnDeviceSample(durationSeconds: Double, elapsedSeconds: Double) {
        guard durationSeconds > 0, elapsedSeconds > 0 else { return }
        var samples = loadSamples()
        samples.append(OnDeviceSample(durationSeconds: durationSeconds, elapsedSeconds: elapsedSeconds))
        if samples.count > maxSamples {
            samples.removeFirst(samples.count - maxSamples)
        }
        saveSamples(samples)
    }

    // MARK: - オンデバイス推定時間（秒）。記録がない場合は nil（「初回のため未計測」表示に使う）
    static func estimateOnDeviceSeconds(forDurationSeconds duration: Double) -> Double? {
        let samples = loadSamples()
        guard !samples.isEmpty else { return nil }
        let ratios = samples.map { $0.elapsedSeconds / max($0.durationSeconds, 1) }
        let averageRatio = ratios.reduce(0, +) / Double(ratios.count)
        return duration * averageRatio
    }

    // MARK: - クラウド概算費用（円）。FR-16の算出式（gemini-3.5-flash-lite・thinking最小時）
    static func estimateCloudCostJPY(forDurationSeconds duration: Double) -> Double {
        let inputTokens = duration * 32
        let inputCostUSD = inputTokens / 1_000_000 * 0.30
        let outputTokensPerMinute = 233.0
        let outputTokens = (duration / 60) * outputTokensPerMinute
        let outputCostUSD = outputTokens / 1_000_000 * 2.50
        return (inputCostUSD + outputCostUSD) * 160
    }

    static func cloudCostText(forDurationSeconds duration: Double) -> String {
        costText(estimateCloudCostJPY(forDurationSeconds: duration))
    }

    // MARK: - 議事録だけの概算費用（FR-23）。出力は録音の長さによらず、約2,000トークンとみなす
    static func minutesCostText(forDurationSeconds duration: Double) -> String {
        costText((duration * 32 / 1_000_000 * 0.30 + 2_000 / 1_000_000 * 2.50) * 160)
    }

    private static func costText(_ yen: Double) -> String { "約\(max(1, Int(yen.rounded(.up))))円" }

    private static func loadSamples() -> [OnDeviceSample] {
        guard let data = UserDefaults.standard.data(forKey: sampleKey),
              let samples = try? JSONDecoder().decode([OnDeviceSample].self, from: data) else {
            return []
        }
        return samples
    }

    private static func saveSamples(_ samples: [OnDeviceSample]) {
        guard let data = try? JSONEncoder().encode(samples) else { return }
        UserDefaults.standard.set(data, forKey: sampleKey)
    }
}
