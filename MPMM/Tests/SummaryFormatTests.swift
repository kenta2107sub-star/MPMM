import XCTest
import CoreData
@testable import MPMM

// FR-05：要約の3つの形式。通信はしない。
@MainActor
final class SummaryFormatTests: XCTestCase {
    private let suite = "SummaryFormatTests"
    private var persistence: PersistenceController!
    private var defaults: UserDefaults!
    private var context: NSManagedObjectContext { persistence.viewContext }
    private var store: SummaryFormatStore { SummaryFormatStore(defaults: defaults) }

    override func setUp() async throws {
        persistence = PersistenceController(inMemory: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        persistence = nil
    }

    private func makeRecording(transcript: String = "文字起こし", summary: String? = nil) throws -> Recording {
        let recording = Recording(context: context)
        recording.id = UUID()
        recording.createdAt = Date()
        recording.status = (summary == nil ? RecordingStatus.transcribed : .summarized).rawValue
        let transcription = Transcription(context: context)
        transcription.id = UUID()
        transcription.recordingId = recording.id
        transcription.text = transcript
        if let summary {
            let saved = Summary(context: context)
            saved.id = UUID()
            saved.recordingId = recording.id
            saved.text = summary
        }
        try context.save()
        return recording
    }

    // MARK: - 指示文

    func testStandardPrompt_isUnchanged() {
        // 形式を選べるようにする前の指示文と1文字も違わないことを、文字数とハッシュ（FNV-1a）で確かめる。
        func hash(_ text: String) -> UInt64 { text.utf8.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 } }
        XCTAssertEqual(SummaryFormat.standard.prompt(for: "本文").count, 1285)
        XCTAssertEqual(hash(SummaryFormat.standard.prompt(for: "本文")), 6852752883666297619)
        XCTAssertEqual(hash(SummaryFormat.standard.mergePrompt("要約")), 76067935858283990)
    }

    func testFixedFormats_nameTheirHeadingsAndDoNotClassify() {
        let headings: [SummaryFormat: [String]] = [
            .brief: ["## 概要（3行以内）", "## 決定事項", "## アクションアイテム"],
            .detailed: ["## 概要（3行以内）", "## 議題ごとの記録", "## 決定事項", "## 保留・宿題", "## アクションアイテム"]
        ]
        for (format, expected) in headings {
            for prompt in [format.prompt(for: "本文の文章"), format.mergePrompt("本文の文章")] {
                let found = prompt.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }
                XCTAssertEqual(found, expected, format.name)
                XCTAssertFalse(prompt.contains("判定ルール"))
                XCTAssertTrue(prompt.contains("| 担当 | 内容 | 期限 |"))
                XCTAssertTrue(prompt.hasSuffix("本文の文章"))
            }
        }
        XCTAssertTrue(SummaryFormat.detailed.prompt(for: "").contains("推測で書かない"))
    }

    func testLongTranscript_keepsFormatWhenMerging() async throws {
        var prompts: [String] = []
        _ = try await SummarizationService.shared.makeSummary(
            of: String(repeating: "あ", count: 40_000), format: .brief, recordingExists: { true },
            send: { prompts.append($0); return "部分\(prompts.count)" }
        )
        XCTAssertEqual(prompts.count, 3)
        XCTAssertEqual(prompts.last, SummaryFormat.brief.mergePrompt("部分1\n\n---\n\n部分2"))
        XCTAssertTrue(prompts.dropLast().allSatisfy { $0.contains("【形式】") })
    }

    // MARK: - 録音ごとの記憶

    func testStore_keepsEachRecordingsChoice() {
        let first = UUID(), second = UUID()
        XCTAssertEqual(store.format(for: first), .standard)

        store.choose(.detailed, for: first)
        store.choose(.brief, for: second)
        XCTAssertEqual(store.format(for: first), .detailed)
        XCTAssertEqual(store.format(for: second), .brief)
        // 選んでいない録音は、前回選んだ形式。
        XCTAssertEqual(store.format(for: UUID()), .brief)
        XCTAssertEqual(store.format(for: nil), .brief)
    }

    func testStore_forgetsDeletedRecordings() throws {
        let kept = try XCTUnwrap(makeRecording().id), deleted = UUID()
        store.choose(.detailed, for: deleted)
        store.choose(.brief, for: kept)
        store.choose(.standard, for: UUID())

        store.removeDeletedRecordings(context: context)
        XCTAssertEqual(store.format(for: kept), .brief)
        XCTAssertEqual(store.format(for: deleted), .standard)
        XCTAssertEqual(defaults.dictionary(forKey: "summaryFormats")?.count, 1)
    }

    // MARK: - 要約と作り直し

    func testSummarize_usesFormatChosenForRecording() async throws {
        let recording = try makeRecording(), id = try XCTUnwrap(recording.id)
        store.choose(.detailed, for: id)
        store.choose(.brief, for: UUID())

        var prompt = ""
        try await SummarizationService.shared.summarize(recordingId: id, context: context, formats: store) { prompt = $0; return "新しい要約" }
        XCTAssertEqual(prompt, SummaryFormat.detailed.prompt(for: "文字起こし"))
        XCTAssertEqual(Summary.fetch(for: id, context: context)?.text, "新しい要約")
        XCTAssertEqual(recording.statusEnum, .summarized)
    }

    func testRemakeFailure_keepsCurrentSummary() async throws {
        let recording = try makeRecording(summary: "今の要約"), id = try XCTUnwrap(recording.id)
        do {
            try await SummarizationService.shared.summarize(recordingId: id, context: context, formats: store) { _ in
                throw SummarizationError.httpError(402)
            }
            XCTFail("失敗を伝えていない")
        } catch SummarizationError.httpError(let code) {
            XCTAssertEqual(code, 402)
        }
        XCTAssertEqual(Summary.fetch(for: id, context: context)?.text, "今の要約")
        XCTAssertEqual(recording.statusEnum, .summarized)
        // 画面を離れている間に失敗しても、開いたときに伝えられるよう理由を残す。
        XCTAssertEqual(recording.lastErrorDetail, "要約に失敗しました（エラーコード: 402）。もう一度試してください。")

        try await SummarizationService.shared.summarize(recordingId: id, context: context, formats: store) { _ in "新しい要約" }
        XCTAssertNil(recording.lastErrorDetail)
    }

    func testDetailScreen_keepsShowingSummaryWhenRemakeFails() async throws {
        let remade = try XCTUnwrap(makeRecording(summary: "今の要約").id), first = try XCTUnwrap(makeRecording().id)
        let viewModel = RecordingDetailViewModel(summarize: { _, _ in throw SummarizationError.httpError(503) })
        await viewModel.startSummarization(recordingId: remade, context: context)
        XCTAssertNil(viewModel.summaryError)
        await viewModel.startSummarization(recordingId: first, context: context)
        XCTAssertEqual(viewModel.summaryError, .httpError(503))
    }

    func testFirstSummaryFailure_isShownAsError() async throws {
        let recording = try makeRecording(), id = try XCTUnwrap(recording.id)
        do {
            try await SummarizationService.shared.summarize(recordingId: id, context: context, formats: store) { _ in
                throw SummarizationError.httpError(503)
            }
            XCTFail("失敗を伝えていない")
        } catch is SummarizationError {}
        XCTAssertEqual(recording.statusEnum, .error)
        XCTAssertEqual(recording.lastErrorDetail, "要約に失敗しました（エラーコード: 503）。もう一度試してください。")
    }
}
