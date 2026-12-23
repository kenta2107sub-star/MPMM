import XCTest
@testable import MPMM

@MainActor
final class UsageTrackerTests: XCTestCase {

    override func setUp() {
        super.setUp()
        UsageTracker.shared.reset()
    }

    override func tearDown() {
        UsageTracker.shared.reset()
        super.tearDown()
    }

    func testReset_clearsAccumulatedTokensAndCost() {
        UsageTracker.shared.record(inputTokens: 1_000_000, outputTokens: 1_000_000)
        UsageTracker.shared.reset()

        XCTAssertEqual(UsageTracker.shared.totalInputTokens, 0)
        XCTAssertEqual(UsageTracker.shared.totalOutputTokens, 0)
        XCTAssertEqual(UsageTracker.shared.formattedCostJPY, "1円未満")
    }

    func testRecord_accumulatesAcrossMultipleCalls() {
        UsageTracker.shared.record(inputTokens: 100, outputTokens: 50)
        UsageTracker.shared.record(inputTokens: 200, outputTokens: 25)

        XCTAssertEqual(UsageTracker.shared.totalInputTokens, 300)
        XCTAssertEqual(UsageTracker.shared.totalOutputTokens, 75)
    }

    func testEstimatedCost_inputOnly_matchesPublishedPricing() {
        // 100万入力トークン = $0.30 → 160円換算で48円
        UsageTracker.shared.record(inputTokens: 1_000_000, outputTokens: 0)

        XCTAssertEqual(UsageTracker.shared.estimatedCostUSD, 0.30, accuracy: 0.0001)
        XCTAssertEqual(UsageTracker.shared.estimatedCostJPY, 48.0, accuracy: 0.01)
        XCTAssertEqual(UsageTracker.shared.formattedCostJPY, "約48円")
    }

    func testEstimatedCost_outputOnly_matchesPublishedPricing() {
        // 10万出力トークン = $0.25 → 160円換算で40円
        UsageTracker.shared.record(inputTokens: 0, outputTokens: 100_000)

        XCTAssertEqual(UsageTracker.shared.estimatedCostUSD, 0.25, accuracy: 0.0001)
        XCTAssertEqual(UsageTracker.shared.formattedCostJPY, "約40円")
    }

    func testFormattedCostJPY_belowOneYen_showsUnderOneYenLabel() {
        UsageTracker.shared.record(inputTokens: 1_000, outputTokens: 0)

        XCTAssertLessThan(UsageTracker.shared.estimatedCostJPY, 1)
        XCTAssertEqual(UsageTracker.shared.formattedCostJPY, "1円未満")
    }

    func testBilledOutputTokens_includesThoughts() throws {
        // FR-10：思考トークンも出力として請求される
        let cases = [
            (#"{"promptTokenCount":10,"candidatesTokenCount":20,"thoughtsTokenCount":5}"#, 25),
            (#"{"promptTokenCount":10,"candidatesTokenCount":20}"#, 20),
            (#"{"promptTokenCount":10,"thoughtsTokenCount":5}"#, 5),
            ("{}", 0)
        ]
        for (json, expected) in cases {
            let usage = try JSONDecoder().decode(GeminiResponse.UsageMetadata.self, from: Data(json.utf8))
            XCTAssertEqual(usage.billedOutputTokens, expected)
        }
    }

    func testEstimateCloudCost_oneHour() {
        // FR-16：入力 3600秒×32×$0.30 + 出力 60分×233×$2.50（いずれも100万トークンあたり）を160円換算
        XCTAssertEqual(TranscriptionEstimator.estimateCloudCostJPY(forDurationSeconds: 3600), 11.12, accuracy: 0.01)
    }
}
