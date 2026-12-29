import XCTest
import CoreData
import UIKit
@testable import MPMM

// 文字起こしと要約の進み具合（FR-22）。本物の通信・モデル・設定は使わない。

// 本物の通信をせず、すぐに失敗の返事を返す。
private final class FailingReplyProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

final class ProgressReadingTests: XCTestCase {
    func testText_marksEstimates() {
        let measured = ProgressReading(kind: .onDevice, percent: 42, isEstimate: false, remainingSeconds: 700)
        XCTAssertEqual(measured.percentText, "42%")
        XCTAssertEqual(measured.remainingText, "残り58%・あと約12分")
        let estimate = ProgressReading(kind: .cloud, percent: 60, isEstimate: true, remainingSeconds: 30)
        XCTAssertEqual(estimate.percentText, "約60%")
        XCTAssertEqual(estimate.remainingText, "残り約40%・あと1分以内")
        XCTAssertEqual(ProgressReading(kind: .cloud, percent: 95, isEstimate: true, isLate: true).remainingText,
                       "残り約5%・予想より時間がかかっています")
        XCTAssertEqual(ProgressReading(kind: .onDevice, percent: 0, isEstimate: false).remainingText, "残り100%")
    }

    func testTimeText() {
        for (seconds, expected) in [(0.0, "あと1分以内"), (60, "あと1分以内"), (61, "あと約2分"), (3600, "あと約1時間"), (3661, "あと約1時間2分")] {
            XCTAssertEqual(ProgressReading.timeText(seconds), expected)
        }
    }

    // MARK: - オンデバイス

    func testOnDevice_usesMeasuredValueAndSpeed() throws {
        var progress = OnDeviceProgress(startedAt: start, durationSeconds: 600, expectedSeconds: 600)
        var reading = try XCTUnwrap(progress.reading(at: start + 60))
        XCTAssertEqual(reading.percent, 0)
        XCTAssertTrue(reading.isPreparing)
        XCTAssertFalse(reading.isEstimate)
        XCTAssertEqual(reading.remainingSeconds, 540)  // 値が届くまでは過去の実測から

        progress.observe(0.1, at: start + 100)
        progress.observe(0.3, at: start + 140)
        reading = try XCTUnwrap(progress.reading(at: start + 141))
        XCTAssertEqual(reading.percent, 30)
        XCTAssertFalse(reading.isPreparing)
        XCTAssertEqual(try XCTUnwrap(reading.remainingSeconds), 139, accuracy: 0.01)  // 0.2を40秒で進む速さ。1秒分だけ先に進んでいる
    }

    func testOnDevice_firstUseHasNoRemainingTimeUntilSpeedIsKnown() throws {
        var progress = OnDeviceProgress(startedAt: start, durationSeconds: 30_000, expectedSeconds: nil)
        XCTAssertNil(try XCTUnwrap(progress.reading(at: start + 10)).remainingSeconds)
        progress.observe(0.2, at: start + 20)
        XCTAssertNil(try XCTUnwrap(progress.reading(at: start + 20)).remainingSeconds)
        progress.observe(0.4, at: start + 40)
        XCTAssertNotNil(try XCTUnwrap(progress.reading(at: start + 40)).remainingSeconds)
    }

    func testOnDevice_neverGoesBackOrReaches100() throws {
        var progress = OnDeviceProgress(startedAt: start, durationSeconds: 30_000, expectedSeconds: nil)
        progress.observe(0.5, at: start + 1)
        progress.observe(0.2, at: start + 2)
        XCTAssertEqual(try XCTUnwrap(progress.reading(at: start + 2)).percent, 50)
        progress.observe(1.4, at: start + 3)
        XCTAssertEqual(try XCTUnwrap(progress.reading(at: start + 3)).percent, 99)
    }

    func testOnDevice_ignoresSuspendedTimeInSpeed() throws {
        var progress = OnDeviceProgress(startedAt: start, durationSeconds: 30_000, expectedSeconds: 600)
        progress.observe(0.1, at: start + 10)
        progress.observe(0.2, at: start + 20)
        progress.interrupt(at: start + 30)  // 1時間止まっていた
        progress.observe(0.3, at: start + 3_630)
        XCTAssertNil(try XCTUnwrap(progress.reading(at: start + 3_630)).remainingSeconds)
        progress.observe(0.4, at: start + 3_640)
        XCTAssertEqual(try XCTUnwrap(progress.reading(at: start + 3_640)?.remainingSeconds), 60, accuracy: 0.2)
    }

    /// 長さ120秒の録音。30秒の区間1つが25%に当たる。
    private func percents(_ progress: OnDeviceProgress, _ seconds: ClosedRange<Int>) -> [Int] {
        seconds.compactMap { progress.reading(at: start + Double($0))?.percent }
    }

    func testOnDevice_movesInsideWindow() {
        // iPhoneで、0%から一気に22%へ飛んだ（2026-12-30）。
        var progress = OnDeviceProgress(startedAt: start, durationSeconds: 120, expectedSeconds: nil)
        var shown: [Int] = []
        for (second, position) in [(10, 6.0), (12, 12), (14, 18), (16, 24), (18, 29)] {
            progress.observeWindow(from: 0, seconds: position, at: start + Double(second))
            shown += percents(progress, second...(second + 1))
        }
        XCTAssertEqual(shown.first, 5)
        XCTAssertEqual(shown, shown.sorted())
        XCTAssertLessThanOrEqual(zip(shown, shown.dropFirst()).map { $1 - $0 }.max() ?? 0, 5)
        XCTAssertEqual(progress.reading(at: start + 18)?.isPreparing, false)
    }

    func testOnDevice_fillsGapsButStopsAtWindowEnd() {
        var progress = OnDeviceProgress(startedAt: start, durationSeconds: 120, expectedSeconds: 100)
        progress.observe(0.25, at: start + 30)
        // 1秒に1%ずつ進み、次の区間の終わり（50%）で待つ。
        XCTAssertEqual(percents(progress, 30...33), [25, 26, 27, 28])
        XCTAssertEqual(percents(progress, 200...200), [50])
        // 進めすぎた後に手前の値が届いても、戻さない。
        progress.observeWindow(from: 0.25, seconds: 6, at: start + 200)
        XCTAssertEqual(percents(progress, 200...260).min(), 50)
    }

    func testOnDevice_lateReportOfPreviousWindowIsIgnored() {
        var progress = OnDeviceProgress(startedAt: start, durationSeconds: 1_200, expectedSeconds: 1_000_000)
        progress.observeWindow(from: 0, seconds: 28, at: start + 10)
        progress.observe(0.025, at: start + 11)
        progress.observeWindow(from: 0.025, seconds: 28, at: start + 11)  // 前の区間の知らせ
        XCTAssertEqual(percents(progress, 11...11), [2])
        progress.observeWindow(from: 0.025, seconds: 12, at: start + 13)
        XCTAssertEqual(percents(progress, 13...13), [3])
    }

    func testCloudSwitchText_showsCost() {
        XCTAssertTrue(CloudSwitchText.message(cost: "約12円", autoSummarize: true).contains("費用は約12円＋要約です"))
        XCTAssertTrue(CloudSwitchText.message(cost: "約12円", autoSummarize: false).contains("費用は約12円です"))
        XCTAssertEqual(TranscriptionEstimator.cloudCostText(forDurationSeconds: 3_600), "約12円")
        XCTAssertEqual(TranscriptionEstimator.cloudCostText(forDurationSeconds: 10), "約1円")
    }

    // MARK: - クラウド

    func testCloud_sendingThenWaiting() {
        var progress = CloudProgress(durationSeconds: 600, expectedWaitSeconds: 100)
        XCTAssertEqual(progress.reading(at: start).percent, 0)
        XCTAssertNil(progress.reading(at: start).remainingSeconds)

        progress.observe(sentBytes: 0, expectedBytes: 1_000, at: start)
        progress.observe(sentBytes: 500, expectedBytes: 1_000, at: start + 10)
        XCTAssertEqual(progress.reading(at: start + 10).percent, 15)
        XCTAssertEqual(progress.reading(at: start + 10).remainingSeconds, 110)

        progress.observe(sentBytes: 1_000, expectedBytes: 1_000, at: start + 20)
        XCTAssertEqual(progress.reading(at: start + 20).percent, 30)
        XCTAssertEqual(progress.reading(at: start + 70).percent, 62)
        XCTAssertEqual(progress.reading(at: start + 70).remainingSeconds, 50)

        let late = progress.reading(at: start + 500)
        XCTAssertEqual(late.percent, 95)
        XCTAssertTrue(late.isLate)
        XCTAssertNil(late.remainingSeconds)
    }

    func testCloud_unknownSizeIsIgnored() {
        var progress = CloudProgress(durationSeconds: 600, expectedWaitSeconds: 100)
        progress.observe(sentBytes: 5, expectedBytes: -1, at: start)
        progress.observe(sentBytes: 0, expectedBytes: 0, at: start)
        XCTAssertNil(progress.sendingSince)
        XCTAssertNil(progress.sentAt)
    }

    // MARK: - 要約

    func testSummary_singleCall() {
        var progress = SummaryProgress(calls: 1, charactersPerCall: 100, expectedCallSeconds: 10, startedAt: start)
        XCTAssertEqual(progress.reading(at: start).percent, 0)
        XCTAssertEqual(progress.reading(at: start + 5).percent, 47)
        XCTAssertEqual(progress.reading(at: start + 60).percent, 95)
        XCTAssertTrue(progress.reading(at: start + 60).isLate)
        progress.finishCall(at: start + 60)
        XCTAssertEqual(progress.reading(at: start + 60).percent, 99)
    }

    func testSummary_splitCallsAdvanceByFinishedCount() {
        var progress = SummaryProgress(calls: 4, charactersPerCall: 100, expectedCallSeconds: 10, startedAt: start)
        XCTAssertEqual(progress.reading(at: start).remainingSeconds, 40)
        progress.finishCall(at: start + 12)
        XCTAssertEqual(progress.reading(at: start + 12).percent, 25)
        progress.finishCall(at: start + 20)
        XCTAssertEqual(progress.reading(at: start + 20).percent, 50)
        XCTAssertEqual(progress.reading(at: start + 25).remainingSeconds, 15)
    }
}

@MainActor
final class ProcessingProgressTrackerTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var time = start
    private let id = UUID()

    override func setUp() async throws {
        suite = UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        time = start
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func makeTracker() -> ProcessingProgressTracker {
        ProcessingProgressTracker(defaults: defaults, now: { [unowned self] in time })
    }

    private func reading(_ tracker: ProcessingProgressTracker, _ id: UUID, _ status: RecordingStatus = .transcribing) -> ProgressReading? {
        tracker.reading(for: id, status: status, at: time)
    }

    func testReading_onlyForMatchingStatus() {
        let tracker = makeTracker()
        XCTAssertNil(reading(tracker, id))
        tracker.startSummary(id, characters: 100, calls: 1)
        XCTAssertNil(reading(tracker, id, .transcribing))
        XCTAssertNil(reading(tracker, id, .summarized))
        XCTAssertNotNil(reading(tracker, id, .summarizing))
        tracker.finishOnDevice(id)  // 別の処理の終わりでは消さない
        XCTAssertNotNil(reading(tracker, id, .summarizing))
        tracker.finishSummary(id)
        XCTAssertNil(reading(tracker, id, .summarizing))
    }

    func testOnDevice_twoAtOnce_fallBackToTime() {
        let tracker = makeTracker(), other = UUID()
        tracker.startOnDevice(id, durationSeconds: 30_000, expectedSeconds: 100)
        tracker.observeOnDevice(id, fraction: 0.8)
        XCTAssertEqual(reading(tracker, id)?.isEstimate, false)
        tracker.startOnDevice(other, durationSeconds: 30_000, expectedSeconds: nil)
        time = start + 50
        XCTAssertEqual(reading(tracker, id)?.isEstimate, true)
        XCTAssertEqual(reading(tracker, id)?.percent, 47)
        XCTAssertNil(reading(tracker, other))  // 初めてで目安もなければ、%を出さない
    }

    func testWatchOnDevice_afterFailedRunStartsFromZero() async throws {
        // WhisperKit 0.9.4は、失敗した回の続きに次の回の値を足す。
        let whisper = Progress(totalUnitCount: 1)
        let failed = Progress(totalUnitCount: 100)
        whisper.addChild(failed, withPendingUnitCount: 1)
        failed.completedUnitCount = 50

        let tracker = makeTracker()
        tracker.startOnDevice(id, durationSeconds: 30_000, expectedSeconds: nil)
        let next = Progress(totalUnitCount: 100)
        whisper.addChild(next, withPendingUnitCount: 1)
        let watching = tracker.watchOnDevice(id, whisper, startingAt: whisper.fractionCompleted)
        defer { watching.cancel() }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(reading(tracker, id)?.percent, 0)

        next.completedUnitCount = 25
        for _ in 0..<50 where reading(tracker, id)?.percent == 0 { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(reading(tracker, id)?.percent, 25)
    }

    func testCloud_continuesAfterRelaunch() {
        let tracker = makeTracker()
        tracker.startCloud(id, durationSeconds: 3_000)  // 待ちの目安は100秒
        tracker.observeCloud(id, sentBytes: 10, expectedBytes: 10)
        time = start + 50

        let relaunched = makeTracker()
        XCTAssertEqual(reading(relaunched, id)?.percent, 62)
        relaunched.dropCloudRuns(except: [id])
        XCTAssertNotNil(reading(relaunched, id))
        relaunched.finishCloud(id, succeeded: true)
        XCTAssertNil(reading(makeTracker(), id))
        // 送信が終わった時刻が正確でない回は、目安を変えない。
        XCTAssertEqual(ProgressEstimates(defaults: defaults).cloudWait(durationSeconds: 3_000), 100)
    }

    func testCloud_dropsRunsWithoutUpload() {
        makeTracker().startCloud(id, durationSeconds: 60)
        let relaunched = makeTracker()
        relaunched.dropCloudRuns(except: [])
        XCTAssertNil(reading(relaunched, id))
        XCTAssertNil(reading(makeTracker(), id))
    }

    func testCloud_learnsOnlyFromSuccess() {
        let tracker = makeTracker()
        func run(succeeded: Bool, interrupted: Bool = false) {
            time = start
            tracker.startCloud(id, durationSeconds: 3_000)
            tracker.observeCloud(id, sentBytes: 10, expectedBytes: 10)
            if interrupted { NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil) }
            time = start + 200
            tracker.finishCloud(id, succeeded: succeeded)
        }
        let estimates = ProgressEstimates(defaults: defaults)
        run(succeeded: false)
        run(succeeded: true, interrupted: true)
        XCTAssertEqual(estimates.cloudWait(durationSeconds: 3_000), 100)
        run(succeeded: true)
        XCTAssertEqual(estimates.cloudWait(durationSeconds: 3_000), 200)
    }

    func testEstimates_keepLastFive() {
        let estimates = ProgressEstimates(defaults: defaults)
        estimates.recordCloudWait(1_000, durationSeconds: 3_000)
        for _ in 0..<5 { estimates.recordCloudWait(50, durationSeconds: 3_000) }
        XCTAssertEqual(estimates.cloudWait(durationSeconds: 3_000), 50, accuracy: 0.01)
    }

    // MARK: - 処理とのつながり

    private func makeRecording(_ context: NSManagedObjectContext, transcript: String) throws -> Recording {
        let recording = Recording(context: context)
        recording.id = id
        recording.createdAt = start
        recording.status = RecordingStatus.transcribed.rawValue
        let transcription = Transcription(context: context)
        transcription.id = UUID()
        transcription.recordingId = id
        transcription.text = transcript
        try context.save()
        return recording
    }

    func testSummarize_reportsEachCallAndClears() async throws {
        let context = PersistenceController(inMemory: true).viewContext
        let recording = try makeRecording(context, transcript: String(repeating: "あ", count: 70_000))
        let tracker = makeTracker(), formats = SummaryFormatStore(defaults: defaults)
        var percents: [Int?] = []
        try await SummarizationService.shared.summarize(recordingId: id, context: context, formats: formats, progress: tracker) { _ in
            percents.append(self.reading(tracker, self.id, .summarizing)?.percent)
            return "要約"
        }
        XCTAssertEqual(percents, [0, 25, 50, 75])  // 3回に分けた要約と、それをまとめる1回
        XCTAssertEqual(recording.statusEnum, .summarized)
        XCTAssertTrue(tracker.runs.isEmpty)
    }

    func testSummarize_failureClears() async throws {
        let context = PersistenceController(inMemory: true).viewContext
        _ = try makeRecording(context, transcript: "文字起こし")
        let tracker = makeTracker(), formats = SummaryFormatStore(defaults: defaults)
        do {
            try await SummarizationService.shared.summarize(recordingId: id, context: context, formats: formats, progress: tracker) { _ in
                throw SummarizationError.httpError(500)
            }
            XCTFail("失敗が伝わらない")
        } catch {}
        XCTAssertTrue(tracker.runs.isEmpty)
        XCTAssertNil(defaults.array(forKey: "summaryCallRatios"))
    }

    func testCloudTranscription_startsAndClearsOnReply() async throws {
        let context = PersistenceController(inMemory: true).viewContext
        let recording = try makeRecording(context, transcript: "前の文章")
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("\(id.uuidString).m4a")
        try Data([1, 2, 3]).write(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }
        recording.filePath = audio.path
        recording.duration = 3_000
        try context.save()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FailingReplyProtocol.self]
        let tracker = makeTracker()
        let service = CloudTranscriptionService(testConfiguration: configuration, defaults: defaults, testContext: context, progress: tracker)
        let prepared = try await service.prepareUpload(
            recordingId: id, context: context, directory: FileManager.default.temporaryDirectory
        )
        XCTAssertEqual(reading(tracker, id)?.percent, 0)

        service.startUpload(of: try XCTUnwrap(prepared), recordingId: id, apiKey: "test")
        for _ in 0..<50 where !tracker.runs.isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertTrue(tracker.runs.isEmpty)
        XCTAssertNil(defaults.data(forKey: "cloudProgressRuns"))
        XCTAssertNil(defaults.array(forKey: "cloudWaitRatios"))
    }

    func testPrepareUpload_failureClears() async throws {
        let context = PersistenceController(inMemory: true).viewContext
        let recording = try makeRecording(context, transcript: "前の文章")
        recording.filePath = "/missing/\(id.uuidString).m4a"
        try context.save()
        let tracker = makeTracker()
        let service = CloudTranscriptionService(testConfiguration: .ephemeral, defaults: defaults, testContext: context, progress: tracker)
        do {
            _ = try await service.prepareUpload(recordingId: id, context: context, directory: FileManager.default.temporaryDirectory)
            XCTFail("失敗が伝わらない")
        } catch {}
        XCTAssertTrue(tracker.runs.isEmpty)
    }
}

// オンデバイスの途中でクラウドに切り替える（FR-04・FR-17）。
@MainActor
final class SwitchToCloudTests: XCTestCase {
    private let id = UUID()
    private var awake: [Bool] = []
    private var isWorking = false

    // WhisperKitと同じく、止める指示を区切りごとに確かめる処理。
    private func work(_ text: String) async -> OnDeviceResult {
        isWorking = true
        for _ in 0..<20 where !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
        await Task { try? await Task.sleep(nanoseconds: 100_000_000) }.value
        isWorking = false
        return OnDeviceResult(text: text, elapsedSeconds: 1)
    }

    private func waitUntilWorking() async throws {
        for _ in 0..<100 where !isWorking { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(isWorking)
    }

    func testJobs_finishedJobCannotBeStopped() async throws {
        let jobs = OnDeviceJobs { self.awake.append($0) }
        let result = try await jobs.run(id) { OnDeviceResult(text: "結果", elapsedSeconds: 1) }
        XCTAssertEqual(result.text, "結果")
        XCTAssertFalse(jobs.stop(id))
        XCTAssertEqual(awake, [true, false])
    }

    func testJobs_stoppedJobReturnsNothingAndNextWaits() async throws {
        let jobs = OnDeviceJobs { self.awake.append($0) }
        let stopped = Task { try await jobs.run(self.id) { await self.work("捨てる") } }
        try await waitUntilWorking()
        XCTAssertTrue(jobs.stop(id))
        XCTAssertEqual(awake, [true, false])
        XCTAssertFalse(jobs.stop(id))

        // 同じ録音をすぐにやり直しても、止めた処理が終わりきってから始まり、結果が入れ替わらない。
        var overlapped = true
        let next = try await jobs.run(id) {
            overlapped = self.isWorking
            return OnDeviceResult(text: "次", elapsedSeconds: 1)
        }
        XCTAssertFalse(overlapped)
        XCTAssertEqual(next.text, "次")
        do {
            _ = try await stopped.value
            XCTFail("止めた処理の結果が返った")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(awake.last, false)
    }

    func testSwitch_stopsThenSendsOnceWithoutError() async throws {
        let context = PersistenceController(inMemory: true).viewContext
        let jobs = OnDeviceJobs { _ in }
        var sent = 0, summarized = 0
        let viewModel = RecordingDetailViewModel(
            transcribeOnDevice: { id, _ in _ = try await jobs.run(id) { await self.work("捨てる") } },
            transcribeInCloud: { _, _ in sent += 1 },
            stopOnDevice: { jobs.stop($0) },
            hasAPIKey: { true },
            autoSummarize: { _ in summarized += 1 }
        )
        let onDevice = Task { await viewModel.startTranscription(method: .onDevice, recordingId: self.id, context: context) }
        try await waitUntilWorking()
        await viewModel.switchToCloud(recordingId: id, context: context)
        await onDevice.value
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(summarized, 0)  // クラウドの後の要約は、CloudTranscriptionServiceが始める
        XCTAssertNil(viewModel.transcriptionError)
        XCTAssertFalse(viewModel.isTranscribing)
    }

    func testSwitch_afterOnDeviceFinished_sendsNothing() async {
        let context = PersistenceController(inMemory: true).viewContext
        var sent = 0
        let viewModel = RecordingDetailViewModel(
            transcribeInCloud: { _, _ in sent += 1 }, stopOnDevice: { _ in false }, hasAPIKey: { true }
        )
        await viewModel.switchToCloud(recordingId: id, context: context)
        XCTAssertEqual(sent, 0)
    }

    func testSwitch_withoutAPIKey_keepsOnDevice() async {
        let context = PersistenceController(inMemory: true).viewContext
        var stopped = 0
        let viewModel = RecordingDetailViewModel(
            transcribeInCloud: { _, _ in XCTFail("送信した") }, stopOnDevice: { _ in stopped += 1; return true }, hasAPIKey: { false }
        )
        await viewModel.switchToCloud(recordingId: id, context: context)
        XCTAssertEqual(stopped, 0)
        XCTAssertTrue(viewModel.showAPIKeyAlert)
    }
}
