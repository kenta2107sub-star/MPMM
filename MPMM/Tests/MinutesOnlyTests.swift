import XCTest
import CoreData
@testable import MPMM

// 本物の通信をせず、決めた返事を返す。
private final class FixedReplyProtocol: URLProtocol {
    static var status = 200
    static var body = ""

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

// FR-23：文字起こしを残さず、音声から議事録だけを作る。
@MainActor
final class MinutesOnlyTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var directory: URL!
    private var persistence: PersistenceController!
    private var tracker: ProcessingProgressTracker!
    private var context: NSManagedObjectContext { persistence.viewContext }
    private var marks: MinutesOnlyStore { MinutesOnlyStore(defaults: defaults) }

    override func setUp() async throws {
        suite = UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        persistence = PersistenceController(inMemory: true)
        tracker = ProcessingProgressTracker(defaults: defaults)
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

    private func makeRecording(_ status: RecordingStatus = .idle, summary: String? = nil) throws -> Recording {
        let recording = Recording(context: context)
        let id = UUID(), audio = directory.appendingPathComponent("\(id.uuidString).m4a")
        try Data([1, 2, 3]).write(to: audio)
        recording.id = id
        recording.createdAt = Date()
        recording.duration = 3_000
        recording.filePath = audio.path
        recording.status = status.rawValue
        if let summary { recording.finishSummary(summary, in: context) }
        try context.save()
        return recording
    }

    private func makeService() -> CloudTranscriptionService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixedReplyProtocol.self]
        return CloudTranscriptionService(testConfiguration: configuration, defaults: defaults, testContext: context, progress: tracker)
    }

    private func reply(_ text: String, _ reason: String = "STOP") -> String {
        #"{"candidates":[{"content":{"parts":[{"text":"\#(text)"}]},"finishReason":"\#(reason)"}]}"#
    }

    private func run(_ recording: Recording, minutesOnly: Bool = true, status: Int = 200, body: String) async throws {
        FixedReplyProtocol.status = status
        FixedReplyProtocol.body = body
        let id = try XCTUnwrap(recording.id)
        let file = try await makeService().prepareUpload(recordingId: id, context: context, directory: directory, minutesOnly: minutesOnly)
        // 送信の途中でアプリが終了し、結果が次の起動で届いた状況。印は保存されたものだけが使える。
        makeService().startUploadAndKeep(try XCTUnwrap(file), id, in: self)
        func isPending() -> Bool { defaults.dictionary(forKey: "cloudTranscriptionPendingTasks")?.isEmpty == false }
        for _ in 0..<100 where isPending() { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertFalse(isPending())
    }

    private func summary(_ recording: Recording) -> String? {
        recording.id.flatMap { Summary.fetch(for: $0, context: context)?.text }
    }

    private func transcript(_ recording: Recording) -> String? {
        recording.id.flatMap { Transcription.fetch(for: $0, context: context)?.text }
    }

    // MARK: - 指示文

    func testAudioPrompt_keepsSameHeadingsAsTextPrompt() {
        func headings(_ prompt: String) -> [String] { prompt.components(separatedBy: "\n").filter { $0.hasPrefix("#") } }
        for format in SummaryFormat.allCases {
            XCTAssertEqual(headings(format.audioPrompt), headings(format.prompt(for: "本文")), format.name)
            XCTAssertFalse(format.audioPrompt.contains("文字起こし"), format.name)
            XCTAssertTrue(format.audioPrompt.contains("| 担当 | 内容 | 期限 |"), format.name)
        }
    }

    func testPrepareUpload_usesChosenFormat() async throws {
        let recording = try makeRecording(), id = try XCTUnwrap(recording.id)
        SummaryFormatStore(defaults: defaults).choose(.brief, for: id)
        for minutesOnly in [true, false] {
            let file = try await makeService().prepareUpload(recordingId: id, context: context, directory: directory, minutesOnly: minutesOnly)
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: try XCTUnwrap(file))) as? [String: Any]
            let parts = try XCTUnwrap((json?["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])
            XCTAssertEqual(parts.first?["text"] as? String == SummaryFormat.brief.audioPrompt, minutesOnly)
            XCTAssertNotNil(parts.last?["inline_data"])
            XCTAssertEqual(json?["generationConfig"] == nil, minutesOnly)
            XCTAssertEqual(recording.statusEnum, minutesOnly ? .summarizing : .transcribing)
            XCTAssertEqual(marks.contains(id), minutesOnly)
        }
    }

    // MARK: - 結果の保存

    func testReply_isSavedOnlyAsSummary() async throws {
        let recording = try makeRecording()
        try await run(recording, body: reply("議事録"))
        XCTAssertEqual(summary(recording), "議事録")
        XCTAssertNil(transcript(recording))
        XCTAssertEqual(recording.statusEnum, .summarized)
        XCTAssertNil(recording.lastErrorDetail)
        XCTAssertTrue(tracker.runs.isEmpty)
    }

    func testCutOffReply_isNotSaved() async throws {
        let recording = try makeRecording()
        try await run(recording, body: reply("途中までの議", "MAX_TOKENS"))
        XCTAssertNil(summary(recording))
        XCTAssertNil(transcript(recording))
        XCTAssertEqual(recording.statusEnum, .error)
        XCTAssertEqual(recording.lastErrorDetail?.contains("途中で切れた"), true)
        XCTAssertFalse(PartialTranscriptStore(defaults: defaults).contains(recording.id))
    }

    func testRemakeFailure_keepsCurrentSummary() async throws {
        let recording = try makeRecording(summary: "今の議事録")
        try await run(recording, status: 503, body: "")
        XCTAssertEqual(summary(recording), "今の議事録")
        XCTAssertEqual(recording.statusEnum, .summarized)
        XCTAssertEqual(recording.lastErrorDetail.map { ErrorAdvice(detail: $0).code }, 503)

        try await run(recording, body: reply("新しい議事録"))
        XCTAssertEqual(summary(recording), "新しい議事録")
        XCTAssertNil(recording.lastErrorDetail)
    }

    func testPreparationFailure_isShownAsSummaryFailure() async throws {
        let recording = try makeRecording(), id = try XCTUnwrap(recording.id)
        recording.filePath = directory.appendingPathComponent("missing.m4a").path
        do {
            _ = try await makeService().prepareUpload(recordingId: id, context: context, directory: directory, minutesOnly: true)
            XCTFail("失敗が伝わらない")
        } catch {}
        XCTAssertEqual(recording.statusEnum, .error)
        XCTAssertTrue(marks.contains(id))
        XCTAssertTrue(tracker.runs.isEmpty)
    }

    func testTranscriptionAfterMinutes_keepsSummaryAndClearsMark() async throws {
        let recording = try makeRecording()
        try await run(recording, body: reply("議事録"))
        try await run(recording, minutesOnly: false, body: reply("発言"))
        XCTAssertEqual(transcript(recording), "発言")
        XCTAssertEqual(summary(recording), "議事録")
        XCTAssertFalse(marks.contains(recording.id))
    }

    // MARK: - 起動時の復旧（FR-15）

    func testRecover_uploadingMinutes_isUntouched() async throws {
        // 未処理に戻すと、結果が届く前にもう一度送れて、二重に料金がかかる。
        let uploading = try makeRecording(.summarizing), stopped = try makeRecording(.summarizing)
        await RecordingRecoveryService.recoverStuckStatuses(context: context, uploadingRecordingIds: [try XCTUnwrap(uploading.id)])
        XCTAssertEqual(uploading.statusEnum, .summarizing)
        XCTAssertEqual(stopped.statusEnum, .idle)
    }

    func testRecover_transcribingWithSummaryOnly_becomesSummarized() async throws {
        let recording = try makeRecording(summary: "議事録")
        recording.status = RecordingStatus.transcribing.rawValue
        await RecordingRecoveryService.recoverStuckStatuses(context: context)
        XCTAssertEqual(recording.statusEnum, .summarized)
    }

    // MARK: - 進み具合と費用

    func testProgress_isShownAsSummaryAndLearnsSeparately() throws {
        let id = UUID(), estimates = ProgressEstimates(defaults: defaults)
        tracker.startCloud(id, durationSeconds: 3_000, minutesOnly: true)
        XCTAssertEqual(tracker.reading(for: id, status: .summarizing, at: Date())?.percentText, "約0%")
        estimates.recordCloudWait(50, durationSeconds: 3_000, minutesOnly: true)
        XCTAssertEqual(estimates.cloudWait(durationSeconds: 3_000, minutesOnly: true), 50)
        XCTAssertEqual(estimates.cloudWait(durationSeconds: 3_000), 100)
    }

    func testProgress_readsRunSavedByPreviousVersion() throws {
        let old = #"{"durationSeconds":60,"expectedWaitSeconds":20,"sentFraction":0.5,"wasInterrupted":false}"#
        let progress = try JSONDecoder().decode(CloudProgress.self, from: Data(old.utf8))
        XCTAssertNil(progress.minutesOnly)
        XCTAssertEqual(progress.reading(at: Date()).percent, 15)
    }

    func testCostAndCard() {
        XCTAssertEqual(TranscriptionEstimator.minutesCostText(forDurationSeconds: 3_600), "約7円")
        let card = TranscriptionMethodCard.minutesOnly(cost: "約7円")
        XCTAssertEqual(card.cost, "約7円")
        XCTAssertEqual(card.notes.first?.text, "録音の音声データがGoogleのサーバーに送信されます")
        XCTAssertTrue(MinutesText.remakeMessage(cost: "約7円").contains("費用は約7円です"))
    }

    // MARK: - 詳細画面

    func testDetail_sendsMinutesOnceAndAsksForKey() async {
        var sent = 0, hasKey = true
        let viewModel = RecordingDetailViewModel(
            transcribeInCloud: { _, _ in XCTFail("文字起こしを始めた") },
            makeMinutes: { _, _ in
                if !hasKey { throw CloudTranscriptionError.apiKeyMissing }
                sent += 1
            },
            autoSummarize: { _ in XCTFail("自動要約を始めた") }
        )
        await viewModel.startTranscription(method: .minutesOnly, recordingId: UUID(), context: context)
        XCTAssertEqual(sent, 1)
        XCTAssertFalse(viewModel.isSummarizing)
        XCTAssertFalse(viewModel.showAPIKeyAlert)

        hasKey = false
        await viewModel.startTranscription(method: .minutesOnly, recordingId: UUID(), context: context)
        XCTAssertEqual(sent, 1)
        XCTAssertTrue(viewModel.showAPIKeyAlert)
        XCTAssertNil(viewModel.transcriptionError)
    }
}

private extension CloudTranscriptionService {
    // 送信が終わるまで、テストがサービスを手放さないようにする。
    func startUploadAndKeep(_ file: URL, _ id: UUID, in test: XCTestCase) {
        test.addTeardownBlock { _ = self }
        startUpload(of: file, recordingId: id, apiKey: "test")
    }
}
