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

// 決めておいた返事を、順番に返す。通信はしない。
private final class ScriptedReplyProtocol: URLProtocol {
    static var replies: [(status: Int, body: String)] = []
    static var sent = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.sent += 1
        let reply = Self.replies.isEmpty ? (status: 500, body: "") : Self.replies.removeFirst()
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

// FR-05・FR-17：Geminiの返事が途中で切れたとき（finishReasonがSTOP以外）。
@MainActor
final class CutOffReplyTests: XCTestCase {
    private let suite = "CutOffReplyTests"
    private var persistence: PersistenceController!
    private var defaults: UserDefaults!
    private var directory: URL!
    private var context: NSManagedObjectContext { persistence.viewContext }
    private var partial: PartialTranscriptStore { PartialTranscriptStore(defaults: defaults) }

    private var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedReplyProtocol.self]
        return configuration
    }

    override func setUp() async throws {
        persistence = PersistenceController(inMemory: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        ScriptedReplyProtocol.replies = []
        ScriptedReplyProtocol.sent = 0
        // 文字起こしの保存後に、本物の要約（FR-18）を始めない。
        let original = UserDefaults.standard.object(forKey: "autoSummarize")
        addTeardownBlock { UserDefaults.standard.set(original, forKey: "autoSummarize") }
        UserDefaults.standard.set(false, forKey: "autoSummarize")
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: directory)
        persistence = nil
    }

    // 使用量は、本物の合計（FR-10）に足されないよう入れない。
    private func reply(_ text: String, _ finishReason: String? = "STOP") -> (status: Int, body: String) {
        let reason = finishReason.map { #","finishReason":"\#($0)""# } ?? ""
        return (200, #"{"candidates":[{"content":{"parts":[{"text":"\#(text)"}]}\#(reason)}]}"#)
    }

    private func makeRecording(_ status: RecordingStatus, transcript: String? = nil, summary: String? = nil) throws -> Recording {
        let recording = Recording(context: context)
        recording.id = UUID()
        recording.createdAt = Date()
        recording.status = status.rawValue
        if let transcript {
            let saved = Transcription(context: context)
            saved.id = UUID()
            saved.recordingId = recording.id
            saved.text = transcript
        }
        if let summary {
            let saved = Summary(context: context)
            saved.id = UUID()
            saved.recordingId = recording.id
            saved.text = summary
        }
        try context.save()
        return recording
    }

    private func text(of recording: Recording) -> String? {
        recording.id.flatMap { Transcription.fetch(for: $0, context: context)?.text }
    }

    private func summaryText(of recording: Recording) -> String? {
        recording.id.flatMap { Summary.fetch(for: $0, context: context)?.text }
    }

    // 詳細画面から要約したときと同じ流れ。通信だけを差し替える。
    private func summarize(_ recording: Recording, replies: [(status: Int, body: String)]) async throws -> RecordingDetailViewModel {
        ScriptedReplyProtocol.replies = replies
        ScriptedReplyProtocol.sent = 0
        let session = URLSession(configuration: configuration)
        let formats = SummaryFormatStore(defaults: defaults)
        let viewModel = RecordingDetailViewModel(summarize: { id, context in
            try await SummarizationService.shared.summarize(recordingId: id, context: context, formats: formats) {
                try await SummarizationService.shared.callGemini(prompt: $0, apiKey: "test", session: session)
            }
        })
        await viewModel.startSummarization(recordingId: try XCTUnwrap(recording.id), context: context)
        return viewModel
    }

    private func transcribe(_ recording: Recording, reply: (status: Int, body: String)) async throws {
        ScriptedReplyProtocol.replies = [reply]
        recording.status = RecordingStatus.transcribing.rawValue
        try context.save()
        let file = directory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: file)
        let service = CloudTranscriptionService(testConfiguration: configuration, defaults: defaults, testContext: context)
        service.startUpload(of: file, recordingId: try XCTUnwrap(recording.id), apiKey: "test")
        for _ in 0..<100 where recording.statusEnum == .transcribing {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertNotEqual(recording.statusEnum, .transcribing)
    }

    // MARK: - 要約

    func testSummary_finishedReply_isSaved() async throws {
        // 終わった理由が書かれていない返事は、これまでどおり完成として扱う。
        for reason in ["STOP", nil] {
            let recording = try makeRecording(.transcribed, transcript: "文字起こし")
            let viewModel = try await summarize(recording, replies: [reply("新しい要約", reason)])
            XCTAssertNil(viewModel.summaryError)
            XCTAssertEqual(summaryText(of: recording), "新しい要約")
            XCTAssertEqual(recording.statusEnum, .summarized)
        }
    }

    func testSummary_cutOffReply_keepsCurrentSummary() async throws {
        for reason in ["MAX_TOKENS", "RECITATION", "SOMETHING_NEW"] {
            let recording = try makeRecording(.summarized, transcript: "文字起こし", summary: "今の要約")
            _ = try await summarize(recording, replies: [reply("途中までの要", reason)])
            XCTAssertEqual(summaryText(of: recording), "今の要約", reason)
            XCTAssertEqual(recording.statusEnum, .summarized, reason)
            XCTAssertEqual(recording.lastErrorDetail?.contains("途中で切れた"), true, reason)
        }
    }

    func testSplitSummary_cutOffPart_stopsSendingAndSavesNothing() async throws {
        let recording = try makeRecording(.transcribed, transcript: String(repeating: "あ", count: 70_000))
        let viewModel = try await summarize(
            recording, replies: [reply("部分1"), reply("部分", "MAX_TOKENS"), reply("部分3"), reply("まとめ")]
        )
        XCTAssertEqual(ScriptedReplyProtocol.sent, 2)
        XCTAssertNil(summaryText(of: recording))
        XCTAssertEqual(recording.statusEnum, .error)
        XCTAssertEqual(viewModel.summaryError?.message.contains("途中で切れた"), true)
        XCTAssertEqual(viewModel.summaryError?.canRetry, true)
    }

    // MARK: - クラウド文字起こし

    func testCloudTranscription_cutOffReply_savesPartWithoutAutoSummary() async throws {
        let recording = try makeRecording(.idle)
        try await transcribe(recording, reply: reply("途中までの文章", "MAX_TOKENS"))
        XCTAssertEqual(text(of: recording), "途中までの文章")
        XCTAssertEqual(recording.statusEnum, .transcribed)
        XCTAssertTrue(partial.contains(recording.id))

        // 途中までの文章に、知らないうちに要約の料金をかけない。
        let complete = try makeRecording(.transcribed, transcript: "最後までの文章")
        UserDefaults.standard.set(true, forKey: "autoSummarize")
        var requested: [UUID?] = []
        await AutoSummarizeService.summarizePendingTranscriptions(
            context: context, partialTranscripts: partial, canStart: { true }
        ) { id, _ in requested.append(id) }
        XCTAssertEqual(requested, [complete.id])
    }

    func testCloudTranscription_completeRedo_replacesPartAndClearsMark() async throws {
        let recording = try makeRecording(.transcribed, transcript: "途中まで")
        partial.set(true, for: try XCTUnwrap(recording.id))
        try await transcribe(recording, reply: reply("最後までの文章"))
        XCTAssertEqual(text(of: recording), "最後までの文章")
        XCTAssertEqual(recording.statusEnum, .transcribed)
        XCTAssertFalse(partial.contains(recording.id))
    }

    func testCloudTranscription_failedRedo_keepsPart() async throws {
        let empty = (status: 200, body: #"{"candidates":[{"finishReason":"SAFETY"}]}"#)
        for (failure, detail) in [((status: 503, body: ""), "503"), (empty, "取得できませんでした")] {
            let recording = try makeRecording(.transcribed, transcript: "途中まで")
            partial.set(true, for: try XCTUnwrap(recording.id))
            try await transcribe(recording, reply: failure)
            XCTAssertEqual(text(of: recording), "途中まで")
            // 「エラー」にすると、要約タブに「要約できませんでした」と出てしまう。
            XCTAssertEqual(recording.statusEnum, .transcribed)
            XCTAssertEqual(recording.lastErrorDetail?.contains(detail), true)
            XCTAssertTrue(partial.contains(recording.id))

            let first = try makeRecording(.idle)
            try await transcribe(first, reply: failure)
            XCTAssertNil(text(of: first))
            XCTAssertEqual(first.statusEnum, .error)
            XCTAssertFalse(partial.contains(first.id))
        }
    }

    func testOnDeviceRedo_clearsMarkOnlyWhenTextIsSaved() async throws {
        let recording = try makeRecording(.transcribing, transcript: "途中まで")
        partial.set(true, for: try XCTUnwrap(recording.id))
        _ = try await TranscriptionService.saveResult("", for: recording.objectID, context: context, partialTranscripts: partial)
        XCTAssertEqual(recording.statusEnum, .transcribed)
        XCTAssertEqual(text(of: recording), "途中まで")
        XCTAssertTrue(partial.contains(recording.id))

        _ = try await TranscriptionService.saveResult("最後まで", for: recording.objectID, context: context, partialTranscripts: partial)
        XCTAssertEqual(text(of: recording), "最後まで")
        XCTAssertFalse(partial.contains(recording.id))
    }

    // MARK: - 記録

    func testBlockedReplyWithoutText_stillReportsUsage() throws {
        // FR-10：文章のない返事にも料金はかかる。
        let json = #"{"candidates":[{"finishReason":"SAFETY"}],"usageMetadata":{"promptTokenCount":7}}"#
        let decoded = try JSONDecoder().decode(GeminiResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.usageMetadata?.promptTokenCount, 7)
        XCTAssertNil(decoded.firstText)

        let refused = #"{"promptFeedback":{"blockReason":"SAFETY"},"usageMetadata":{"promptTokenCount":7}}"#
        XCTAssertEqual(try JSONDecoder().decode(GeminiResponse.self, from: Data(refused.utf8)).usageMetadata?.promptTokenCount, 7)
    }

    func testPartialMark_isForgottenWithRecording() throws {
        let kept = try XCTUnwrap(makeRecording(.transcribed).id), deleted = UUID()
        partial.set(true, for: kept)
        partial.set(true, for: deleted)
        partial.removeDeletedRecordings(context: context)
        XCTAssertTrue(partial.contains(kept))
        XCTAssertFalse(partial.contains(deleted))
    }
}

// 使い捨て：画面を画像に書き出す。main には入れない。
import SwiftUI

@MainActor
final class NoticeShots: XCTestCase {
    func testShots() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.viewContext
        let out = URL(fileURLWithPath: "/tmp/mpmm-shots")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let sentence = "それでは定例を始めます。まず来月の予定から確認します。資料は木曜までに共有してください。"
        let cases: [(name: String, partial: Bool, status: RecordingStatus, detail: String?, summary: Bool)] = [
            ("1-partial", true, .transcribed, nil, false),
            ("2-partial-with-summary", true, .summarized, nil, true),
            ("3-redo-failed-503", true, .transcribed, "クラウド文字起こしに失敗しました（エラーコード: 503）。もう一度試してください。", true),
            ("4-redo-failed-402", true, .transcribed, "クラウド文字起こしに失敗しました（エラーコード: 402）。もう一度試してください。", false),
            ("5-summary-cut-off", false, .error, SummaryDetailError.truncated.message, false),
            ("6-remake-cut-off", false, .summarized, SummaryDetailError.truncated.message, true)
        ]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for item in cases {
            let recording = Recording(context: context)
            recording.id = UUID()
            recording.title = "週次の定例"
            recording.createdAt = Date()
            recording.duration = 3600
            recording.status = item.status.rawValue
            recording.lastErrorDetail = item.detail
            let transcription = Transcription(context: context)
            transcription.id = UUID()
            transcription.recordingId = recording.id
            transcription.text = String(repeating: sentence, count: 12)
            if item.summary {
                let summary = Summary(context: context)
                summary.id = UUID()
                summary.recordingId = recording.id
                summary.text = "# 議事録\n\n## 概要（3行以内）\n- 来月の予定を確認した\n\n## 決定事項\n- 資料は木曜までに共有する"
            }
            try context.save()
            PartialTranscriptStore().set(item.partial, for: try XCTUnwrap(recording.id))

            for (suffix, size) in [("normal", DynamicTypeSize.large), ("large", .accessibility2)] {
                let view = NavigationStack { RecordingDetailView(recording: recording, onDelete: {}) }
                    .environment(\.managedObjectContext, context)
                    .environment(\.dynamicTypeSize, size)
                    .preferredColorScheme(.dark)
                let window = UIWindow(windowScene: scene)
                window.overrideUserInterfaceStyle = .dark
                window.rootViewController = UIHostingController(rootView: view)
                window.makeKeyAndVisible()
                try await Task.sleep(nanoseconds: 1_500_000_000)
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
                    .write(to: out.appendingPathComponent("\(item.name)-\(suffix).jpg"))
                window.isHidden = true
            }
        }
    }
}
