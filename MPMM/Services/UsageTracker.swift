import Foundation

// MARK: - Gemini API 利用量トラッカー
//
// Google側の実際の請求額を取得するAPIは存在しないため、
// レスポンスの usageMetadata から自前でトークン数を積算し、
// 公開されている単価から概算金額を算出する（実際の請求額とは一致しない場合がある）。

@MainActor
final class UsageTracker: ObservableObject {
    static let shared = UsageTracker()

    // gemini-3.5-flash-lite 標準料金（100万トークンあたりのドル。入力は文字・音声とも同じ、出力は思考トークンを含む。2026-12-23確認）
    private let inputPricePerMillionUSD = 0.30
    private let outputPricePerMillionUSD = 2.50
    // 概算換算レート（2026年7月時点のドル円相場を参考にした固定値）
    private let usdToJpyRate = 160.0

    private let inputTokensKey = "geminiUsageInputTokens"
    private let outputTokensKey = "geminiUsageOutputTokens"

    @Published private(set) var totalInputTokens: Int
    @Published private(set) var totalOutputTokens: Int

    private init() {
        let ud = UserDefaults.standard
        totalInputTokens = ud.integer(forKey: inputTokensKey)
        totalOutputTokens = ud.integer(forKey: outputTokensKey)
    }

    func record(inputTokens: Int, outputTokens: Int) {
        totalInputTokens += inputTokens
        totalOutputTokens += outputTokens
        let ud = UserDefaults.standard
        ud.set(totalInputTokens, forKey: inputTokensKey)
        ud.set(totalOutputTokens, forKey: outputTokensKey)
    }

    func reset() {
        totalInputTokens = 0
        totalOutputTokens = 0
        let ud = UserDefaults.standard
        ud.set(0, forKey: inputTokensKey)
        ud.set(0, forKey: outputTokensKey)
    }

    var estimatedCostUSD: Double {
        let inputCost = Double(totalInputTokens) / 1_000_000 * inputPricePerMillionUSD
        let outputCost = Double(totalOutputTokens) / 1_000_000 * outputPricePerMillionUSD
        return inputCost + outputCost
    }

    var estimatedCostJPY: Double {
        estimatedCostUSD * usdToJpyRate
    }

    var formattedCostJPY: String {
        let yen = estimatedCostJPY
        if yen < 1 {
            return "1円未満"
        }
        return "約\(Int(yen.rounded()))円"
    }
}
