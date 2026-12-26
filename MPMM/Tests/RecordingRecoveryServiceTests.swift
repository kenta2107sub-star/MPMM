import XCTest
import CoreData
import AVFoundation
import UIKit
@testable import MPMM

// 通信せず、返事も返さない。送信中の状態を保つために使う。
private final class UnansweredURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

final class PendingImportServiceTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var pending: URL { root.appendingPathComponent("PendingImports", isDirectory: true) }
    private var recordings: URL { root.appendingPathComponent("recordings", isDirectory: true) }
    private var fixture: URL { root.appendingPathComponent("fixture.m4a") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        buffer.frameLength = buffer.frameCapacity
        samples.update(repeating: 0, count: Int(buffer.frameLength))
        let file = try AVAudioFile(forWriting: fixture, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount
        ])
        try file.write(from: buffer)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func audioURL(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        try FileManager.default.copyItem(at: fixture, to: url)
        return url
    }

    @MainActor
    func testPermanentMediaErrorsDiscardQueuedAudio() async throws {
        // FR-21：正規音声を使い、解析処理のエラーだけを差し替える。
        let codes: [AVError.Code] = [
            .invalidSourceMedia, .fileFormatNotRecognized, .fileFailedToParse,
            .failedToParse, .undecodableMediaData, .formatUnsupported
        ]
        let errors = try Dictionary(uniqueKeysWithValues: codes.map { code in
            (try audioURL(in: pending).lastPathComponent, NSError(domain: AVFoundationErrorDomain, code: code.rawValue))
        })
        let context = PersistenceController(inMemory: true).viewContext

        await PendingImportService.importPendingFiles(context: context, pendingDir: pending, recordingsDir: recordings) { asset in
            throw try XCTUnwrap(errors[asset.url.lastPathComponent])
        }

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pending.path), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: recordings.path))
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 0)
    }

    @MainActor
    func testRetryableErrorsKeepAudioUntilSuccessfulImport() async throws {
        // FR-21：一時的な障害や原因不明の失敗から、実際の音声解析で再開できる。
        let codes: [AVError.Code] = [.decoderTemporarilyUnavailable, .mediaServicesWereReset,
                                     .operationCancelled, .failedToLoadMediaData, .decodeFailed, .unknown]
        let failures = codes.map { NSError(domain: AVFoundationErrorDomain, code: $0.rawValue) } + [
            CocoaError(.fileReadNoPermission) as NSError,
            NSError(domain: NSOSStatusErrorDomain, code: AVError.Code.fileFailedToParse.rawValue)
        ]
        let errors = try Dictionary(uniqueKeysWithValues: failures.map { error in
            (try audioURL(in: pending).lastPathComponent, error)
        })
        let context = PersistenceController(inMemory: true).viewContext
        let request = NSFetchRequest<Recording>(entityName: "Recording")

        await PendingImportService.importPendingFiles(context: context, pendingDir: pending, recordingsDir: recordings) { asset in
            throw try XCTUnwrap(errors[asset.url.lastPathComponent])
        }

        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: pending.path)), Set(errors.keys))
        XCTAssertEqual(try context.count(for: request), 0)

        for _ in 0..<2 {
            await PendingImportService.importPendingFiles(context: context, pendingDir: pending, recordingsDir: recordings)
        }

        let expectedDuration = try await AVURLAsset(url: fixture).load(.duration).seconds
        XCTAssertGreaterThan(expectedDuration, 0)
        let rows = try context.fetch(request)
        XCTAssertEqual(rows.count, errors.count)
        XCTAssertEqual(Set(rows.compactMap { $0.id?.uuidString }), Set(errors.keys.map { String($0.dropLast(".m4a".count)) }))
        for row in rows {
            let path = try XCTUnwrap(row.filePath)
            XCTAssertEqual(URL(fileURLWithPath: path).deletingLastPathComponent().path, recordings.path)
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
            XCTAssertEqual(row.duration, expectedDuration, accuracy: 0.001)
            XCTAssertEqual(row.status, RecordingStatus.idle.rawValue)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pending.path), [])
    }

    @MainActor
    func testPermanentMediaErrorDoesNotDiscardMovedAudio() async throws {
        // FR-21：中断からの再開時に解析に失敗しても、移動済みの音声は保持する。
        try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        let destination = try audioURL(in: recordings)
        let marker = pending.appendingPathComponent(destination.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("importing")
        try Data().write(to: marker)
        let context = PersistenceController(inMemory: true).viewContext

        await PendingImportService.importPendingFiles(context: context, pendingDir: pending, recordingsDir: recordings) { _ in
            throw NSError(domain: AVFoundationErrorDomain, code: AVError.Code.fileFailedToParse.rawValue)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 0)
    }

    @MainActor
    func testImport_acceptsWAVAndAIFFQueuedWithM4AExtension() async throws {
        // FR-21：Share Extensionは形式によらず.m4aとして保存する。中身がWAV・AIFFでも破棄しない。
        for ext in ["wav", "aiff"] {
            let source = root.appendingPathComponent("source.\(ext)")
            try writePCM(to: source, bigEndian: ext == "aiff")
            try FileManager.default.moveItem(
                at: source, to: pending.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
            )
        }
        let context = PersistenceController(inMemory: true).viewContext

        await PendingImportService.importPendingFiles(context: context, pendingDir: pending, recordingsDir: recordings)

        let rows = try context.fetch(NSFetchRequest<Recording>(entityName: "Recording"))
        XCTAssertEqual(rows.count, 2)
        for row in rows {
            XCTAssertEqual(row.duration, 1, accuracy: 0.01)
            XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(row.filePath)))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pending.path), [])
    }

    private func writePCM(to url: URL, bigEndian: Bool) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = buffer.frameCapacity
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: bigEndian
        ])
        try file.write(from: buffer)
    }
}

final class RecordingRecoveryServiceTests: XCTestCase {

    private static let model = PersistenceController.preview.container.managedObjectModel
    private var context: NSManagedObjectContext!
    private var directory: URL!
    private var recordingsDirectory: URL!
    private var pendingDeletions: PendingRecordingDeletions!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        recordingsDirectory = directory.appendingPathComponent("recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
        pendingDeletions = PendingRecordingDeletions(recordingsDirectory: recordingsDirectory)
        context = try openSQLiteContext()
    }

    override func tearDownWithError() throws {
        context = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func openSQLiteContext() throws -> NSManagedObjectContext {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: Self.model)
        try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil,
            at: directory.appendingPathComponent("test.sqlite"), options: nil
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return context
    }

    private func makeAudioFile(for id: UUID) throws -> URL {
        let file = recordingsDirectory.appendingPathComponent("\(id.uuidString).m4a")
        try Data([1, 2, 3]).write(to: file)
        return file
    }

    @discardableResult
    private func makeRecording(status: RecordingStatus) -> Recording {
        let recording = Recording(context: context)
        recording.id = UUID()
        recording.title = "テスト録音"
        recording.status = status.rawValue
        recording.createdAt = Date()
        return recording
    }

    private func makeTranscription(for recordingId: UUID, text: String) {
        let t = Transcription(context: context)
        t.id = UUID()
        t.recordingId = recordingId
        t.text = text
        t.createdAt = Date()
        t.isEdited = false
    }

    private func makeSummary(for recordingId: UUID, text: String) {
        let s = Summary(context: context)
        s.id = UUID()
        s.recordingId = recordingId
        s.text = text
        s.createdAt = Date()
    }

    @MainActor
    func testRecover_transcribing_withNoTranscription_resetsToIdle() async throws {
        let recording = makeRecording(status: .transcribing)
        try context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .idle)
    }

    @MainActor
    func testRecover_transcribing_withSavedTranscription_resetsToTranscribed() async throws {
        let recording = makeRecording(status: .transcribing)
        makeTranscription(for: recording.id!, text: "文字起こし済みのテキスト")
        try context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .transcribed)
    }

    @MainActor
    func testRecover_summarizing_withNothingSaved_resetsToIdle() async throws {
        let recording = makeRecording(status: .summarizing)
        try context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .idle)
    }

    @MainActor
    func testRecover_summarizing_withTranscriptionOnly_resetsToTranscribed() async throws {
        let recording = makeRecording(status: .summarizing)
        makeTranscription(for: recording.id!, text: "文字起こし済みのテキスト")
        try context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .transcribed)
    }

    @MainActor
    func testRecover_summarizing_withSavedSummary_resetsToSummarized() async throws {
        let recording = makeRecording(status: .summarizing)
        makeTranscription(for: recording.id!, text: "文字起こし済みのテキスト")
        makeSummary(for: recording.id!, text: "要約済みのテキスト")
        try context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .summarized)
    }

    @MainActor
    func testRecover_nonStuckStatus_isUntouched() async throws {
        let recording = makeRecording(status: .transcribed)
        try context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .transcribed)
    }

    func testRecoverInterrupted_keepsReadableAudioAndMarksTheRest() throws {
        // FR-15：録音中にアプリが終了した行。閉じてあるm4a、書き込みの途中で切れたm4a、ファイルなしの3通り。
        let closed = makeRecording(status: .recording)
        let truncated = makeRecording(status: .recording)
        let missing = makeRecording(status: .recording)
        let closedURL = recordingsDirectory.appendingPathComponent("\(try XCTUnwrap(closed.id).uuidString).m4a")
        let truncatedURL = recordingsDirectory.appendingPathComponent("\(try XCTUnwrap(truncated.id).uuidString).m4a")
        try writeAAC(to: closedURL, seconds: 2, copyBeforeClosing: truncatedURL)
        closed.filePath = closedURL.path
        truncated.filePath = truncatedURL.path
        missing.filePath = recordingsDirectory.appendingPathComponent("missing.m4a").path
        try context.save()
        let truncatedData = try Data(contentsOf: truncatedURL)
        XCTAssertFalse(truncatedData.isEmpty)

        RecordingRecoveryService.recoverInterruptedRecordings(in: context)

        XCTAssertEqual(closed.statusEnum, .idle)
        XCTAssertEqual(closed.duration, 2, accuracy: 0.2)
        XCTAssertNil(closed.lastErrorDetail)
        for recording in [truncated, missing] {
            XCTAssertEqual(recording.statusEnum, .error)
            XCTAssertEqual(recording.duration, 0)
            XCTAssertEqual(recording.lastErrorDetail, "録音中にアプリが終了したため、音声を読み込めませんでした。")
        }
        // 読めない音声も自動では消さない。
        XCTAssertEqual(try Data(contentsOf: truncatedURL), truncatedData)
        XCTAssertFalse(context.hasChanges)
    }

    func testRecoverInterrupted_otherStatuses_areUntouched() throws {
        let statuses: [RecordingStatus] = [.idle, .transcribing, .transcribed, .summarizing, .summarized, .error]
        let recordings = statuses.map { makeRecording(status: $0) }
        recordings.forEach { $0.duration = 42 }
        try context.save()

        RecordingRecoveryService.recoverInterruptedRecordings(in: context)

        XCTAssertEqual(recordings.map(\.statusEnum), statuses)
        XCTAssertEqual(recordings.map(\.duration), statuses.map { _ in 42 })
    }

    func testRecoverInterrupted_keepsAudioWhenAppCrashesWhileRecording() throws {
        // FR-02・FR-15：異常終了や電池切れでは、ファイルを閉じる機会がない。
        let recording = makeRecording(status: .recording)
        let url = recordingsDirectory.appendingPathComponent("\(try XCTUnwrap(recording.id).uuidString).m4a")
        try writeAAC(to: directory.appendingPathComponent("recording.m4a"), seconds: 5, copyBeforeClosing: url,
                     settings: AudioRecorderService.recordingSettings)
        recording.filePath = url.path
        try context.save()

        RecordingRecoveryService.recoverInterruptedRecordings(in: context)

        XCTAssertEqual(recording.statusEnum, .idle)
        XCTAssertEqual(recording.duration, 5, accuracy: 1)
    }

    func testFinalize_convertsADTSToM4AWithoutLosingLength() async throws {
        // FR-02：ADTSのままでは、再生の長さが正しく出ない。
        let url = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try writeADTS(to: url, seconds: 5)
        XCTAssertEqual([UInt8](try Data(contentsOf: url).prefix(1)), [0xFF])

        await RecordingFinalizer.finalize(url)

        XCTAssertEqual(try Data(contentsOf: url).dropFirst(4).prefix(4), Data("ftyp".utf8))
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        XCTAssertEqual(duration, 5, accuracy: 0.2)
        XCTAssertEqual(try AVAudioPlayer(contentsOf: url).duration, 5, accuracy: 0.2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: recordingsDirectory.path), [url.lastPathComponent])
    }

    func testFinalize_leavesOtherAndUnreadableFilesUntouched() async throws {
        // FR-02：m4a・壊れたADTS・空のファイル。変換できない音声を失わない。
        let m4a = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        let closed = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try writeAAC(to: closed, seconds: 1, copyBeforeClosing: m4a)
        let broken = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try Data([0xFF, 0xF1, 1, 2, 3]).write(to: broken)
        let empty = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try Data().write(to: empty)
        for url in [m4a, closed, broken, empty] {
            let before = try Data(contentsOf: url)
            await RecordingFinalizer.finalize(url)
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
    }

    func testLoadDuration_emptyFileIsZeroAndUnreadableFileIsUnknown() async throws {
        // FR-02：空のファイルは「録音データなし」とし、読めないだけの音声は消さない。
        let url = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try Data().write(to: url)
        let empty = await AudioRecorderService.loadDuration(of: url)
        XCTAssertEqual(empty, 0)

        let other = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try Data("broken".utf8).write(to: other)
        let unreadable = await AudioRecorderService.loadDuration(of: other)
        XCTAssertNil(unreadable)
    }

    func testFinalize_doesNotRestoreAudioDeletedDuringConversion() async throws {
        // FR-12
        let url = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try writeADTS(to: url, seconds: 1)
        var converted = false
        await RecordingFinalizer.finalize(url) { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
            try FileManager.default.removeItem(at: url)
            converted = true
        }
        XCTAssertTrue(converted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testFinalize_leavesAudioWaitingForDeletion() async throws {
        // FR-12：入れ替えると、削除のやり直しで別のファイルとみなされ、消えずに残る。
        let url = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try writeADTS(to: url, seconds: 1)
        XCTAssertNotNil(try pendingDeletions.prepare(for: url.path))
        let before = try Data(contentsOf: url)

        await RecordingFinalizer.finalize(url)
        XCTAssertEqual(try Data(contentsOf: url), before)

        pendingDeletions.recover(in: context)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testFinalize_leavesNoCopyInTemporaryDirectory() async throws {
        // NF-02・FR-12
        let url = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try writeADTS(to: url, seconds: 1)
        await RecordingFinalizer.finalize(url)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: RecordingFinalizer.workingDirectory.path), [])

        let left = RecordingFinalizer.workingDirectory.appendingPathComponent("left", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try Data([1]).write(to: left.appendingPathComponent("source.aac"))
        RecordingFinalizer.removeLeftovers()
        XCTAssertFalse(FileManager.default.fileExists(atPath: RecordingFinalizer.workingDirectory.path))
    }

    func testFinalizeAll_skipsAudioBeingRecorded() async throws {
        // FR-15：起動時の処理の間に、新しい録音が始まっている場合がある。
        let left = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        let current = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        for url in [left, current] { try writeADTS(to: url, seconds: 1) }
        let before = try Data(contentsOf: current)

        await RecordingFinalizer.finalizeAll(in: recordingsDirectory) { $0.lastPathComponent == current.lastPathComponent }

        XCTAssertEqual(try Data(contentsOf: left).dropFirst(4).prefix(4), Data("ftyp".utf8))
        XCTAssertEqual(try Data(contentsOf: current), before)
    }

    // 名前は.m4a、中身はADTS。
    private func writeADTS(to url: URL, seconds: Int) throws {
        try writeAAC(to: directory.appendingPathComponent(UUID().uuidString), seconds: seconds, copyBeforeClosing: url, settings: [
            AVAudioFileTypeKey: Int(kAudioFileAAC_ADTSType), AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 1
        ])
    }

    // copyBeforeClosing：録音中にアプリが落ちたときと同じ、閉じる前のファイルの写し。
    private func writeAAC(to url: URL, seconds: Int, copyBeforeClosing: URL, settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 1
    ]) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData?[0]).update(repeating: 0, count: Int(buffer.frameLength))
        let file = try AVAudioFile(forWriting: url, settings: settings)
        for _ in 0..<seconds { try file.write(from: buffer) }
        try FileManager.default.copyItem(at: url, to: copyBeforeClosing)
    }

    func testDelete_removesAllAssociatedRowsAndAudio() throws {
        let recording = makeRecording(status: .summarized)
        let recordingId = try XCTUnwrap(recording.id)
        let other = makeRecording(status: .summarized)
        let otherId = try XCTUnwrap(other.id)
        let file = try makeAudioFile(for: recordingId)
        recording.filePath = file.path
        for _ in 0..<2 {
            makeTranscription(for: recordingId, text: "文字起こし")
            makeSummary(for: recordingId, text: "要約")
        }
        makeTranscription(for: otherId, text: "別の文字起こし")
        makeSummary(for: otherId, text: "別の要約")
        try context.save()

        // FR-12：同じ録音IDの派生データが複数件あっても全件を削除する。
        try recording.deleteWithAssociatedData(in: context, pendingDeletions: pendingDeletions)

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try context.fetch(NSFetchRequest<Recording>(entityName: "Recording")).map(\.id), [otherId])
        XCTAssertEqual(try context.fetch(NSFetchRequest<Transcription>(entityName: "Transcription")).map(\.recordingId), [otherId])
        XCTAssertEqual(try context.fetch(NSFetchRequest<Summary>(entityName: "Summary")).map(\.recordingId), [otherId])
    }

    func testDelete_fileRemovalError_keepsRecordingAndAssociatedRows() throws {
        let recording = makeRecording(status: .summarized)
        let recordingId = try XCTUnwrap(recording.id)
        let file = try makeAudioFile(for: recordingId)
        recording.filePath = file.path
        makeTranscription(for: recordingId, text: "文字起こし")
        makeSummary(for: recordingId, text: "要約")
        try context.save()
        let objectID = recording.objectID

        let refusingDeletions = PendingRecordingDeletions(
            recordingsDirectory: recordingsDirectory, fileManager: RefusingFileRemoval()
        )
        XCTAssertThrowsError(try recording.deleteWithAssociatedData(in: context, pendingDeletions: refusingDeletions)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(recording.isDeleted)
        XCTAssertFalse(context.hasChanges)
        context.reset()
        let restored = try XCTUnwrap(context.existingObject(with: objectID) as? Recording)
        XCTAssertEqual(restored.id, recordingId)
        XCTAssertEqual(Transcription.fetch(for: recordingId, context: context)?.text, "文字起こし")
        XCTAssertEqual(Summary.fetch(for: recordingId, context: context)?.text, "要約")

        try restored.deleteWithAssociatedData(in: context, pendingDeletions: pendingDeletions)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 0)
    }

    func testDelete_saveError_rollsBackRowsAndAllowsRetry() throws {
        let recording = makeRecording(status: .summarized)
        let recordingId = try XCTUnwrap(recording.id)
        let file = try makeAudioFile(for: recordingId)
        let audioData = try Data(contentsOf: file)
        recording.filePath = file.path
        makeTranscription(for: recordingId, text: "文字起こし")
        makeSummary(for: recordingId, text: "要約")
        try context.save()

        let deletionContext = RefusingSaveContext(concurrencyType: .mainQueueConcurrencyType)
        deletionContext.persistentStoreCoordinator = context.persistentStoreCoordinator
        let target = try XCTUnwrap(deletionContext.existingObject(with: recording.objectID) as? Recording)

        // FR-12：保存に失敗しても行が消えた状態を残さず、同じ録音を再試行できる。
        XCTAssertThrowsError(try target.deleteWithAssociatedData(in: deletionContext, pendingDeletions: pendingDeletions)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .persistentStoreSave)
        }
        XCTAssertEqual(try Data(contentsOf: file), audioData)
        XCTAssertFalse(target.isDeleted)
        XCTAssertFalse(deletionContext.hasChanges)
        XCTAssertNotNil(Transcription.fetch(for: recordingId, context: deletionContext))
        XCTAssertNotNil(Summary.fetch(for: recordingId, context: deletionContext))
        deletionContext.failingSave = nil
        try target.deleteWithAssociatedData(in: deletionContext, pendingDeletions: pendingDeletions)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try deletionContext.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 0)
        XCTAssertNil(Transcription.fetch(for: recordingId, context: deletionContext))
        XCTAssertNil(Summary.fetch(for: recordingId, context: deletionContext))
    }

    func testDelete_failedAudioRemovalAndRollbackSave_recoversOnNextLaunch() throws {
        let recording = makeRecording(status: .idle)
        let id = try XCTUnwrap(recording.id)
        let file = try makeAudioFile(for: id)
        recording.filePath = file.path
        try context.save()

        let deletionContext = RefusingSaveContext(concurrencyType: .mainQueueConcurrencyType)
        deletionContext.persistentStoreCoordinator = context.persistentStoreCoordinator
        deletionContext.failingSave = 2
        let target = try XCTUnwrap(deletionContext.existingObject(with: recording.objectID) as? Recording)
        let refusingDeletions = PendingRecordingDeletions(
            recordingsDirectory: recordingsDirectory, fileManager: RefusingFileRemoval()
        )

        // FR-12：音声削除に失敗し、さらにDB行を書き戻せなかった場合も次回起動時に復旧する。
        XCTAssertThrowsError(try target.deleteWithAssociatedData(in: deletionContext, pendingDeletions: refusingDeletions)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .persistentStoreSave)
        }
        XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]))
        let marker = pendingDeletions.markerURL(for: id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))

        context = try openSQLiteContext()
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 0)
        pendingDeletions.recover(in: context)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testDelete_markerRemovalError_retriesOnlyMarkerOnNextLaunch() throws {
        let recording = makeRecording(status: .idle)
        let id = try XCTUnwrap(recording.id)
        let file = try makeAudioFile(for: id)
        recording.filePath = file.path
        try context.save()
        let marker = pendingDeletions.markerURL(for: id)
        let refusingDeletions = PendingRecordingDeletions(
            recordingsDirectory: recordingsDirectory, fileManager: RefusingFileRemoval(onlyAt: marker.path)
        )

        // FR-12：DBと音声の削除が済んだ後は、マーカー除去だけを再試行する。
        XCTAssertNoThrow(try recording.deleteWithAssociatedData(in: context, pendingDeletions: refusingDeletions))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))

        context = try openSQLiteContext()
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 0)
        pendingDeletions.recover(in: context)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testDelete_rejectsAudioOutsideRecordingsDirectory() throws {
        let recording = makeRecording(status: .idle)
        let id = try XCTUnwrap(recording.id)
        let file = directory.appendingPathComponent("\(id.uuidString).m4a")
        try Data([4, 5]).write(to: file)
        recording.filePath = file.path
        try context.save()

        // FR-12：UUIDが一致しても、録音ディレクトリの外は削除対象にしない。
        XCTAssertThrowsError(try recording.deleteWithAssociatedData(in: context, pendingDeletions: pendingDeletions)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteInvalidFileName)
        }
        XCTAssertEqual(try Data(contentsOf: file), Data([4, 5]))
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 1)
    }

    func testPendingDeletion_recoveryKeepsAudioWhenSQLiteStillReferencesIt() throws {
        let recording = makeRecording(status: .idle)
        let id = try XCTUnwrap(recording.id)
        let file = try makeAudioFile(for: id)
        recording.filePath = file.path
        try context.save()
        let marker = try XCTUnwrap(pendingDeletions.prepare(for: file.path))
        XCTAssertEqual(marker, pendingDeletions.markerURL(for: id))
        XCTAssertEqual(marker.path, recordingsDirectory.path + "/.pending-deletions/\(id.uuidString).json")

        // FR-12：マーカー保存後、DB保存前の中断を再現する。
        context = try openSQLiteContext()
        pendingDeletions.recover(in: context)
        pendingDeletions.recover(in: context)

        XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 1)
    }

    func testPendingDeletion_recoveryRetriesAudioRemovalAfterSQLiteCommit() throws {
        let recording = makeRecording(status: .idle)
        let id = try XCTUnwrap(recording.id)
        let file = try makeAudioFile(for: id)
        recording.filePath = file.path
        try context.save()
        let marker = try XCTUnwrap(pendingDeletions.prepare(for: file.path))
        context.delete(recording)
        try context.save()

        // FR-12：DB保存後、音声削除前の中断と、復旧時のファイル操作障害を再現する。
        context = try openSQLiteContext()
        let refusingDeletions = PendingRecordingDeletions(
            recordingsDirectory: recordingsDirectory, fileManager: RefusingFileRemoval()
        )
        refusingDeletions.recover(in: context)
        XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))

        pendingDeletions.recover(in: context)
        pendingDeletions.recover(in: context)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 0)
    }

    func testPendingDeletion_recoveryKeepsReplacementAudioAndUnrelatedDirectory() throws {
        let id = UUID()
        let file = try makeAudioFile(for: id)
        let marker = try XCTUnwrap(pendingDeletions.prepare(for: file.path))
        let replacement = recordingsDirectory.appendingPathComponent("replacement")
        try Data([4, 5]).write(to: replacement)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: replacement, to: file)
        let unrelated = marker.deletingLastPathComponent().appendingPathComponent("unrelated", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: false)
        let unrelatedFile = unrelated.appendingPathComponent("fixture")
        try Data([6]).write(to: unrelatedFile)

        // FR-12：同名の別ファイルと、マーカー形式に該当しない項目は残す。
        pendingDeletions.recover(in: context)
        XCTAssertEqual(try Data(contentsOf: file), Data([4, 5]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(try Data(contentsOf: unrelatedFile), Data([6]))
    }

    @MainActor
    func testTranscriptionCompletion_afterDelete_doesNotSaveResult() async throws {
        let recording = makeRecording(status: .transcribing)
        let recordingId = try XCTUnwrap(recording.id)
        // FR-12：音声が既にない状態でも録音を削除できる。
        recording.filePath = recordingsDirectory.appendingPathComponent("\(recordingId.uuidString).m4a").path
        try context.save()
        let objectID = recording.objectID
        try recording.deleteWithAssociatedData(in: context, pendingDeletions: pendingDeletions)

        // FR-04：モデル完了を疑似入力し、削除後に派生データが作られないことを確かめる。
        for text in ["遅れて到着した文字起こし", ""] {
            let saved = try await TranscriptionService.saveResult(text, for: objectID, context: context)
            XCTAssertFalse(saved)
        }
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 0)
        XCTAssertNil(Transcription.fetch(for: recordingId, context: context))
        XCTAssertFalse(context.hasChanges)
    }

    @MainActor
    func testTranscriptionCompletion_existingRecording_savesResult() async throws {
        let recording = makeRecording(status: .transcribing)
        let recordingId = try XCTUnwrap(recording.id)
        try context.save()

        let saved = try await TranscriptionService.saveResult("文字起こし", for: recording.objectID, context: context)

        XCTAssertTrue(saved)
        XCTAssertEqual(recording.statusEnum, .transcribed)
        XCTAssertEqual(Transcription.fetch(for: recordingId, context: context)?.text, "文字起こし")
    }

    @MainActor
    func testTranscriptionCompletion_replacesPreviousErrorDetail() async throws {
        let recording = makeRecording(status: .transcribing)
        recording.lastErrorDetail = "前回のクラウド文字起こしの失敗"
        try context.save()

        // FR-04：オンデバイス側の失敗・成功でも、前回の文言を残さない。
        _ = try await TranscriptionService.saveResult("", for: recording.objectID, context: context)
        XCTAssertEqual(recording.statusEnum, .error)
        XCTAssertEqual(recording.lastErrorDetail, "文字起こしに失敗しました。もう一度試してください。")

        _ = try await TranscriptionService.saveResult("文字起こし", for: recording.objectID, context: context)
        XCTAssertNil(recording.lastErrorDetail)
    }

    @MainActor
    func testRecover_keepsTranscribingWhileUploadContinues() async throws {
        let uploading = makeRecording(status: .transcribing)
        let interrupted = makeRecording(status: .transcribing)
        try context.save()

        // FR-15・FR-17：OSが送信を続けている録音は「中断」ではない。
        await RecordingRecoveryService.recoverStuckStatuses(
            context: context, uploadingRecordingIds: [try XCTUnwrap(uploading.id)]
        )

        XCTAssertEqual(uploading.statusEnum, .transcribing)
        XCTAssertEqual(interrupted.statusEnum, .idle)
    }

    func testAudioPath_findsFileAfterContainerMoved() throws {
        let file = try makeAudioFile(for: UUID())
        let oldPath = "/var/mobile/Containers/Data/Application/OLD/Documents/recordings/\(file.lastPathComponent)"

        XCTAssertEqual(RecordingFileLocation.currentPath(for: oldPath, in: recordingsDirectory), file.path)
        XCTAssertEqual(RecordingFileLocation.currentPath(for: file.path, in: recordingsDirectory), file.path)
        // 音声がどこにもなければ記録されたパスを返し、呼び出し元の「見つかりません」処理に任せる。
        let missing = "/old/recordings/\(UUID().uuidString).m4a"
        XCTAssertEqual(RecordingFileLocation.currentPath(for: missing, in: recordingsDirectory), missing)
    }

    func testDelete_removesAudioAfterContainerMoved() throws {
        let recording = makeRecording(status: .idle)
        let file = try makeAudioFile(for: try XCTUnwrap(recording.id))
        recording.filePath = "/old/Documents/recordings/\(file.lastPathComponent)"
        try context.save()

        try recording.deleteWithAssociatedData(in: context, pendingDeletions: pendingDeletions)

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try context.count(for: NSFetchRequest<Recording>(entityName: "Recording")), 0)
    }

    @MainActor
    func testCancelOrphanedUploads_stopsOnlyDeletedRecording() async throws {
        // FR-12：送信中の録音を消したら、その送信だけを止める。
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnansweredURLProtocol.self]
        let service = CloudTranscriptionService(testConfiguration: configuration, defaults: defaults)

        let recordings = [makeRecording(status: .transcribing), makeRecording(status: .transcribing)]
        let ids = try recordings.map { try XCTUnwrap($0.id) }
        let files = ids.map { directory.appendingPathComponent("upload-\($0.uuidString)") }
        for (id, file) in zip(ids, files) {
            try Data([1, 2, 3]).write(to: file)
            service.startUpload(of: file, recordingId: id, apiKey: "test")
        }
        try context.save()

        await service.cancelOrphanedUploads(context: context)
        try await Task.sleep(nanoseconds: 300_000_000)
        var active = await service.activeRecordingIds()
        XCTAssertEqual(active, Set(ids))

        context.delete(recordings[0])
        try context.save()
        await service.cancelOrphanedUploads(context: context)
        for _ in 0..<50 where FileManager.default.fileExists(atPath: files[0].path) {
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        active = await service.activeRecordingIds()
        XCTAssertEqual(active, [ids[1]])
        XCTAssertFalse(FileManager.default.fileExists(atPath: files[0].path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: files[1].path))
        let saved = defaults.dictionary(forKey: "cloudTranscriptionPendingTasks") as? [String: String]
        XCTAssertEqual(saved.map { Array($0.values) }, [ids[1].uuidString])
    }

    func testIsFullySent() {
        // FR-12：送り終えた送信は止めず、使用量を記録する。大きさが分からない間は送り終えたとみなさない。
        let cases: [(Int64, Int64, Bool)] = [(0, 100, false), (99, 100, false), (100, 100, true), (0, 0, false), (5, -1, false)]
        for (sent, expected, result) in cases {
            XCTAssertEqual(CloudTranscriptionService.isFullySent(sentBytes: sent, expectedBytes: expected), result)
        }
    }

    @MainActor
    func testMakeSummary_stopsSendingAfterRecordingIsDeleted() async throws {
        // FR-05・FR-12：3回に分ける長さ。1回目の途中で録音を消す。
        let text = String(repeating: "あ", count: 70_000)
        var exists = true
        var sent = 0
        let summary = try await SummarizationService.shared.makeSummary(
            of: text, recordingExists: { exists }, send: { _ in sent += 1; exists = false; return "要約" }
        )
        XCTAssertNil(summary)
        XCTAssertEqual(sent, 1)

        exists = true
        sent = 0
        let complete = try await SummarizationService.shared.makeSummary(
            of: text, recordingExists: { exists }, send: { _ in sent += 1; return "要約\(sent)" }
        )
        XCTAssertEqual(complete, "要約4")  // 3回に分けた要約と、それをまとめる1回
        XCTAssertEqual(sent, 4)
    }

    @MainActor
    func testPrepareUpload_writesRequestBody() async throws {
        let recording = makeRecording(status: .idle)
        let id = try XCTUnwrap(recording.id)
        recording.filePath = try makeAudioFile(for: id).path
        try context.save()

        let prepared = try await CloudTranscriptionService.shared.prepareUpload(
            recordingId: id, context: context, directory: directory
        )

        XCTAssertEqual(recording.statusEnum, .transcribing)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: try XCTUnwrap(prepared))) as? [String: Any]
        let contents = try XCTUnwrap(json?["contents"] as? [[String: Any]])
        let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
        let audio = try XCTUnwrap(parts.last?["inline_data"] as? [String: String])
        XCTAssertEqual(audio["mime_type"], "audio/mp4")
        XCTAssertEqual(audio["data"], Data([1, 2, 3]).base64EncodedString())
        // FR-17：Gemini 3系は thinkingBudget ではなく thinkingLevel で指定する
        let generationConfig = try XCTUnwrap(json?["generationConfig"] as? [String: Any])
        XCTAssertEqual(generationConfig["thinkingConfig"] as? [String: String], ["thinkingLevel": "MINIMAL"])
    }

    @MainActor
    func testPrepareUpload_oversizedAudio_sendsCompactCopy() async throws {
        // FR-17・FR-21：上限を超える、拡張子が.m4aのWAV。音は右チャンネルだけに入れる。
        let recording = makeRecording(status: .idle)
        let source = try makeStereoWAV(for: try XCTUnwrap(recording.id), seconds: 60)
        recording.filePath = source.path
        try context.save()
        let original = try Data(contentsOf: source)
        let uploads = try makeUploadsDirectory()

        let prepared = try await CloudTranscriptionService.shared.prepareUpload(
            recordingId: try XCTUnwrap(recording.id), context: context, directory: uploads, maxAudioBytes: 400_000
        )

        let request = try XCTUnwrap(prepared)
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: uploads.path), [request.lastPathComponent])
        let audio = try inlineAudio(in: request)
        XCTAssertEqual(audio.mimeType, "audio/mp4")
        XCTAssertLessThanOrEqual(audio.data.count, 400_000)

        let sent = directory.appendingPathComponent("sent.m4a")
        try audio.data.write(to: sent)
        let file = try AVAudioFile(forReading: sent)
        XCTAssertEqual(file.fileFormat.sampleRate, 16_000)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(Double(file.length) / 16_000, 60, accuracy: 0.2)
        // 先頭・中央・末尾のどこにも音が残っている。
        for second in [1, 30, 58] {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_000))
            file.framePosition = AVAudioFramePosition(second * 16_000)
            try file.read(into: buffer)
            let samples = UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData?[0]), count: Int(buffer.frameLength))
            XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.1, "\(second)秒")
        }
    }

    @MainActor
    func testPrepareUpload_stillOversizedAfterCompacting_reportsLimit() async throws {
        let recording = makeRecording(status: .idle)
        recording.filePath = try makeStereoWAV(for: try XCTUnwrap(recording.id), seconds: 2).path
        try context.save()
        let uploads = try makeUploadsDirectory()

        do {
            _ = try await CloudTranscriptionService.shared.prepareUpload(
                recordingId: try XCTUnwrap(recording.id), context: context, directory: uploads, maxAudioBytes: 1_000
            )
            XCTFail("失敗するはずの準備が成功した")
        } catch CloudTranscriptionError.fileTooLargeForInline {
            // FR-17 エラー④
        }
        XCTAssertEqual(recording.statusEnum, .error)
        XCTAssertEqual(recording.lastErrorDetail, "音声ファイルのサイズが上限を超えています。")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: uploads.path), [])
    }

    @MainActor
    func testPrepareUpload_largestInlineAudio_fitsRequestLimit() async throws {
        // 0xFFの並びはbase64で全て「/」になり、余分な文字が付くと上限を大きく超える。
        let recording = makeRecording(status: .idle)
        let file = try makeAudioFile(for: try XCTUnwrap(recording.id))
        try Data(repeating: 0xFF, count: CloudTranscriptionService.maxInlineAudioBytes).write(to: file)
        recording.filePath = file.path
        try context.save()

        let prepared = try await CloudTranscriptionService.shared.prepareUpload(
            recordingId: try XCTUnwrap(recording.id), context: context, directory: directory
        )

        let size = try XCTUnwrap(prepared).resourceValues(forKeys: [.fileSizeKey]).fileSize
        XCTAssertLessThanOrEqual(try XCTUnwrap(size), 100_000_000)
    }

    private func makeUploadsDirectory() throws -> URL {
        let uploads = directory.appendingPathComponent("uploads", isDirectory: true)
        try FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true)
        return uploads
    }

    private func inlineAudio(in request: URL) throws -> (mimeType: String?, data: Data) {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: request)) as? [String: Any]
        let contents = try XCTUnwrap(json?["contents"] as? [[String: Any]])
        let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
        let audio = try XCTUnwrap(parts.last?["inline_data"] as? [String: String])
        return (audio["mime_type"], try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(audio["data"]))))
    }

    private func makeStereoWAV(for id: UUID, seconds: Int) throws -> URL {
        let url = recordingsDirectory.appendingPathComponent("\(id.uuidString).m4a")
        let file = try AVAudioFile(forWriting: url, settings: [
            AVAudioFileTypeKey: kAudioFileWAVEType,
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false
        ])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100))
        buffer.frameLength = buffer.frameCapacity
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for frame in 0..<Int(buffer.frameLength) {
            channels[0][frame] = 0
            channels[1][frame] = 0.8 * sin(Float(frame) * 2 * .pi * 440 / 44_100)
        }
        for _ in 0..<seconds { try file.write(from: buffer) }
        return url
    }

    @MainActor
    func testPrepareUpload_failuresNeverLeaveTranscribing() async throws {
        let unwritable = makeRecording(status: .idle)
        unwritable.filePath = try makeAudioFile(for: try XCTUnwrap(unwritable.id)).path
        let missingAudio = makeRecording(status: .idle)
        missingAudio.filePath = recordingsDirectory.appendingPathComponent("missing.m4a").path
        try context.save()

        // FR-17：送信用ファイルを書き込めない場合と、音声がない場合。
        let cases: [(Recording, URL, String)] = [
            (unwritable, directory.appendingPathComponent("not-created"), "リクエストの作成に失敗しました。"),
            (missingAudio, directory, "音声ファイルが見つかりません。")
        ]
        for (recording, destination, detail) in cases {
            do {
                _ = try await CloudTranscriptionService.shared.prepareUpload(
                    recordingId: try XCTUnwrap(recording.id), context: context, directory: destination
                )
                XCTFail("失敗するはずの準備が成功した")
            } catch {
                XCTAssertTrue(error is CloudTranscriptionError)
            }
            XCTAssertEqual(recording.statusEnum, .error)
            XCTAssertEqual(recording.lastErrorDetail, detail)
        }
    }

    @MainActor
    func testAutoSummarize_skipsRecordingSummarizedWhileWaiting() async throws {
        enableAutoSummarize()
        let recordings = [makeRecording(status: .transcribed), makeRecording(status: .transcribed)]
        try context.save()

        // FR-18：1件目を待つ間に、もう1件を手動で要約した状況を再現する。
        var requested: [UUID] = []
        await AutoSummarizeService.summarizePendingTranscriptions(context: context, canStart: { true }) { id, _ in
            requested.append(id)
            for other in recordings where other.id != id {
                other.status = RecordingStatus.summarized.rawValue
            }
        }

        XCTAssertEqual(requested.count, 1)
    }

    @MainActor
    func testAutoSummarize_waitsUntilAppIsActive() async throws {
        enableAutoSummarize()
        for _ in 0..<2 { makeRecording(status: .transcribed) }
        try context.save()

        // FR-18：前面にない間は始めず、途中で前面から外れたら残りを次に回す。
        var isActive = false
        var requested: [UUID] = []
        func run(leavingAfterEach leaves: Bool) async {
            await AutoSummarizeService.summarizePendingTranscriptions(context: context, canStart: { isActive }) { id, _ in
                requested.append(id)
                try self.setStatus(.summarized, for: id)
                if leaves { isActive = false }
            }
        }
        await run(leavingAfterEach: false)
        XCTAssertEqual(requested.count, 0)
        isActive = true
        await run(leavingAfterEach: true)
        XCTAssertEqual(requested.count, 1)
        isActive = true
        await run(leavingAfterEach: false)
        XCTAssertEqual(requested.count, 2)
        XCTAssertEqual(Set(requested).count, 2)
    }

    @MainActor
    func testAutoSummarize_overlappingCallsRunOneAtATime() async throws {
        enableAutoSummarize()
        makeRecording(status: .transcribed)
        try context.save()

        // FR-18：要約中に別の文字起こしが終わり、もう一度呼ばれた状況を再現する。
        var requested: [UUID] = []
        var overlapped = false
        await AutoSummarizeService.summarizePendingTranscriptions(context: context, canStart: { true }) { id, context in
            requested.append(id)
            if requested.count == 1 {
                self.makeRecording(status: .transcribed)
                try context.save()
                await AutoSummarizeService.summarizePendingTranscriptions(context: context, canStart: { true }) { _, _ in
                    overlapped = true
                }
            }
            try self.setStatus(.summarized, for: id)
        }

        XCTAssertFalse(overlapped)
        XCTAssertEqual(requested.count, 2)
        XCTAssertEqual(Set(requested).count, 2)
    }

    @MainActor
    func testAutoSummarize_retriesUnreadableKeyOnNextCall() async throws {
        enableAutoSummarize()
        makeRecording(status: .transcribed)
        try context.save()

        // FR-18：APIキーを読めないと状態は変わらない。同じ回で繰り返さず、次の回で試す。
        var attempts = 0
        for expected in 1...2 {
            await AutoSummarizeService.summarizePendingTranscriptions(context: context, canStart: { true }) { _, _ in
                attempts += 1
                throw SummarizationError.apiKeyMissing
            }
            XCTAssertEqual(attempts, expected)
        }
    }

    @MainActor
    func testDetailOnDeviceTranscription_continuesToAutoSummary() async throws {
        // FR-04 手順8：成功したときだけ要約へ続き、その時点で「文字起こし中」の表示は終わっている。
        var shouldFail = false
        var transcribingWhenSummarized: [Bool] = []
        weak var shown: RecordingDetailViewModel?
        let viewModel = RecordingDetailViewModel(
            transcribeOnDevice: { _, _ in
                XCTAssertEqual(shown?.isTranscribing, true)
                if shouldFail { throw TranscriptionServiceError.modelNotReady }
            },
            autoSummarize: { _ in transcribingWhenSummarized.append(shown?.isTranscribing ?? true) }
        )
        shown = viewModel

        await viewModel.startTranscription(method: .onDevice, recordingId: UUID(), context: context)
        XCTAssertEqual(transcribingWhenSummarized, [false])
        XCTAssertNil(viewModel.transcriptionError)

        shouldFail = true
        await viewModel.startTranscription(method: .onDevice, recordingId: UUID(), context: context)
        XCTAssertEqual(transcribingWhenSummarized, [false])
        XCTAssertEqual(viewModel.transcriptionError, .processingFailed)
        XCTAssertFalse(viewModel.isTranscribing)
    }

    private func enableAutoSummarize() {
        let key = "autoSummarize"
        let original = UserDefaults.standard.object(forKey: key)
        addTeardownBlock { UserDefaults.standard.set(original, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
    }

    private func setStatus(_ status: RecordingStatus, for id: UUID) throws {
        let request = NSFetchRequest<Recording>(entityName: "Recording")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        try XCTUnwrap(context.fetch(request).first).status = status.rawValue
        try context.save()
    }
}

private final class RefusingFileRemoval: FileManager, @unchecked Sendable {
    private let refusedPath: String?

    init(onlyAt path: String? = nil) {
        refusedPath = path
        super.init()
    }

    override func removeItem(atPath path: String) throws {
        if refusedPath == nil || refusedPath == path {
            throw CocoaError(.fileWriteNoPermission)
        }
        try super.removeItem(atPath: path)
    }
}

private final class RefusingSaveContext: NSManagedObjectContext {
    var failingSave: Int? = 1
    private var saveCount = 0

    override func save() throws {
        saveCount += 1
        if saveCount == failingSave { throw CocoaError(.persistentStoreSave) }
        try super.save()
    }
}

final class RecordingControlTests: XCTestCase {
    @MainActor
    func testLiveActivityStopWithoutActiveRecorderPreservesStoredRows() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.viewContext

        // FR-02・FR-19：古いIDと重複停止で保存済みの録音を消さない。
        for status in [RecordingStatus.idle, .recording] {
            let recording = Recording(context: context)
            let recordingId = UUID()
            recording.id = recordingId
            recording.status = status.rawValue
            recording.duration = 42
            try context.save()
            let objectId = recording.objectID

            await RecordingViewModel.stopRecordingFromLiveActivity(recordingId: recordingId, context: context)
            await RecordingViewModel.stopRecordingFromLiveActivity(recordingId: recordingId, context: context)

            let storedRecording = try XCTUnwrap(context.existingObject(with: objectId) as? Recording)
            XCTAssertFalse(storedRecording.isDeleted)
            XCTAssertEqual(storedRecording.statusEnum, status)
            XCTAssertEqual(storedRecording.duration, 42)
        }
    }
}

// FR-02 エラー②：マイクを使わず、録音部品と通知を差し替えて中断を再現する。
private final class StubRecorder: AVAudioRecorder {
    var time: Double = 0
    private(set) var stopCount = 0
    private var active = false

    override var currentTime: TimeInterval { time }
    override var isRecording: Bool { active }
    override func record() -> Bool { active = true; return true }
    override func pause() { active = false }
    override func stop() { active = false; stopCount += 1 }
    override func updateMeters() {}
    override func averagePower(forChannel channelNumber: Int) -> Float { -60 }

    // OSが録音を止めてファイルを閉じた状態。
    func interrupt() { active = false; time = 0 }
}

private final class StubRecorderService: AudioRecorderService {
    let stub: StubRecorder
    let recordingId = UUID()
    var afterBegin: () async -> Void = {}

    init(stub: StubRecorder) {
        self.stub = stub
        super.init()
    }

    override func requestPermission() async -> Bool { true }

    override func startRecording(context: NSManagedObjectContext) async throws -> Recording {
        try begin(stub, recordingId: recordingId)
        await afterBegin()
        let recording = Recording(context: context)
        recording.id = recordingId
        recording.filePath = stub.url.path
        recording.status = RecordingStatus.recording.rawValue
        try context.save()
        return recording
    }
}

@MainActor
final class RecordingInterruptionTests: XCTestCase {
    private var directory: URL!
    private var persistence: PersistenceController!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        persistence = PersistenceController(inMemory: true)
    }

    override func tearDown() async throws {
        persistence = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testInterruption_whileRecording_savesAudioRecordedSoFar() async throws {
        let service = try makeService(readableSeconds: 2)
        let viewModel = try await start(service)
        service.stub.time = 2
        _ = service.currentAveragePower()
        service.stub.interrupt()

        post(.began)
        try await waitUntil { viewModel.error != nil }

        XCTAssertEqual(viewModel.error, .interrupted)
        XCTAssertFalse(viewModel.isRecording)
        XCTAssertFalse(viewModel.shouldShowMethodSheet)
        XCTAssertFalse(viewModel.shouldDismissAfterExternalStop)
        try assertSaved(service, duration: 2)
    }

    func testInterruption_whilePaused_savesAudioRecordedSoFar() async throws {
        let service = try makeService(readableSeconds: 1)
        let viewModel = try await start(service)
        service.stub.time = 1
        viewModel.pauseRecording()
        try await waitUntil { viewModel.isPaused }
        service.stub.interrupt()

        post(.began)
        try await waitUntil { viewModel.error != nil }

        XCTAssertEqual(viewModel.error, .interrupted)
        XCTAssertFalse(viewModel.isPaused)
        try assertSaved(service, duration: 1)
    }

    func testInterruption_unreadableAudio_isKeptWithRecordedTime() async throws {
        let service = try makeService(readableSeconds: nil)
        let viewModel = try await start(service)
        service.stub.time = 7
        _ = service.currentAveragePower()
        service.stub.interrupt()

        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        try await waitUntil { viewModel.error != nil }

        XCTAssertEqual(viewModel.error, .interrupted)
        try assertSaved(service, duration: 7)
    }

    func testInterruption_whileStartIsFinishing_isNotMissed() async throws {
        let service = try makeService(readableSeconds: 1)
        service.afterBegin = { [weak self, weak service] in
            self?.post(.began)
            try? await self?.waitUntil { service?.interruptedRecordingId != nil }
            // 保存前に「再開」を押しても、閉じたファイルへ録音し直さない。
            service?.stub.interrupt()
            if let service { service.resumeRecording(recordingId: service.recordingId) }
            XCTAssertEqual(service?.stub.isRecording, false)
        }
        let viewModel = RecordingViewModel(recorderService: service)
        await viewModel.startRecording(context: persistence.viewContext)

        XCTAssertEqual(viewModel.error, .interrupted)
        try assertSaved(service, duration: 1)
    }

    func testInterruption_withoutAudio_removesRecording() async throws {
        let service = try makeService(readableSeconds: nil)
        let viewModel = try await start(service)

        post(.began)
        try await waitUntil { viewModel.error != nil }

        XCTAssertEqual(viewModel.error, .durationZero)
        XCTAssertEqual(try persistence.viewContext.count(for: Recording.fetchRequest()), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.stub.url.path))
    }

    func testNameAfterStop_isSavedOnlyWhenGiven() async throws {
        // FR-14：止めた直後の名前。空のままなら、録音の題名を変えない。
        let key = "autoTranscribe", previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        let context = persistence.viewContext
        let service = try makeService(readableSeconds: 1)
        let viewModel = try await start(service)
        let recording = try XCTUnwrap(context.fetch(NSFetchRequest<Recording>(entityName: "Recording")).first)
        recording.title = "2026/12/25 10:15"

        let showsSheet = await viewModel.stopRecording(context: context)
        XCTAssertTrue(showsSheet)
        viewModel.namePendingRecording("  \n", context: context)
        XCTAssertEqual(recording.title, "2026/12/25 10:15")

        viewModel.namePendingRecording(" 営業定例 ", context: context)
        XCTAssertEqual(recording.title, "営業定例")
        XCTAssertFalse(context.hasChanges)
    }

    func testUnrelatedNotifications_keepRecording() async throws {
        let service = try makeService(readableSeconds: 1)
        post(.began)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(service.interruptedRecordingId)

        let viewModel = try await start(service)
        post(.ended)
        post(.began, reason: 1)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertNil(service.interruptedRecordingId)
        XCTAssertTrue(viewModel.isRecording)
        XCTAssertNil(viewModel.error)
        await viewModel.stopRecording(context: persistence.viewContext, presentMethodChoice: false)
    }

    func testAppTermination_closesAudioFileImmediately() async throws {
        let service = try makeService(readableSeconds: 1)
        let viewModel = try await start(service)
        XCTAssertEqual(service.stub.stopCount, 0)

        // FR-02・FR-15：通知から戻るとプロセスが終わるため、その場で閉じる。
        NotificationCenter.default.post(name: UIApplication.willTerminateNotification, object: nil)

        XCTAssertEqual(service.stub.stopCount, 1)
        await viewModel.stopRecording(context: persistence.viewContext, presentMethodChoice: false)
    }

    // MARK: - 補助

    private func makeService(readableSeconds: Double?) throws -> StubRecorderService {
        let url = directory.appendingPathComponent("\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: 8000.0,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]
        let stub = try StubRecorder(url: url, settings: settings)
        if let readableSeconds {
            let frames = AVAudioFrameCount(readableSeconds * 8000)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            try AVAudioFile(forWriting: url, settings: settings).write(from: buffer)
        } else {
            try Data("broken".utf8).write(to: url)
        }
        return StubRecorderService(stub: stub)
    }

    private func start(_ service: StubRecorderService) async throws -> RecordingViewModel {
        let viewModel = RecordingViewModel(recorderService: service)
        await viewModel.startRecording(context: persistence.viewContext)
        XCTAssertTrue(viewModel.isRecording)
        XCTAssertNil(viewModel.error)
        return viewModel
    }

    private func post(_ type: AVAudioSession.InterruptionType, reason: UInt = 0) {
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: type.rawValue, AVAudioSessionInterruptionReasonKey: reason
        ])
    }

    // 壊れた音声の長さを読む処理が、GitHubの混んだMacで5秒を超えたことがある。満たせばすぐ抜けるので、長めに待つ。
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(60)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), "60秒以内に条件を満たさなかった")
    }

    private func assertSaved(_ service: StubRecorderService, duration: Double) throws {
        let recordings = try persistence.viewContext.fetch(Recording.fetchRequest()) as? [Recording]
        XCTAssertEqual(recordings?.count, 1)
        let recording = try XCTUnwrap(recordings?.first)
        XCTAssertEqual(recording.statusEnum, .idle)
        XCTAssertEqual(recording.duration, duration, accuracy: 0.05)
        XCTAssertFalse(recording.hasChanges)
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.stub.url.path))
    }
}

final class ServiceLogicTests: XCTestCase {

    func testApp_registersNoURLScheme() {
        // FR-11：登録すると、他のアプリやWebページのリンクからも録音を始められてしまう。
        XCTAssertEqual(Bundle.main.bundleIdentifier?.contains("MPMM"), true)
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes"))
    }
    func testFinalDuration_keepsAudioWhenDurationCannotBeLoaded() {
        // FR-02：0秒を返すと呼び出し元が録音を削除する。
        XCTAssertEqual(AudioRecorderService.finalDuration(loaded: 12, recordedTime: 11), 12)
        XCTAssertEqual(AudioRecorderService.finalDuration(loaded: nil, recordedTime: 11), 11)
        XCTAssertEqual(AudioRecorderService.finalDuration(loaded: .nan, recordedTime: 11), 11)
        XCTAssertEqual(AudioRecorderService.finalDuration(loaded: 0, recordedTime: 0), 0)
        XCTAssertEqual(AudioRecorderService.finalDuration(loaded: nil, recordedTime: .nan), 0)
    }

    @MainActor
    func testMethodSheet_showsWhatAutoSummarySends() {
        // FR-16：自動要約がオンなら、オンデバイスでも文章が送られ、要約の料金がかかる。
        let on = TranscriptionMethodCard.onDevice(time: "約5分", autoSummarize: true)
        XCTAssertEqual(on.cost, "0円＋要約")
        XCTAssertEqual(on.notes.map(\.text), [
            "音声はiPhoneの外に出ません。終わるまでアプリを開いたままにしてください",
            "自動要約がオンのため、文字起こしの文章はGoogleのサーバーに送信され、料金がかかります"
        ])
        let cloudOn = TranscriptionMethodCard.cloud(cost: "約12円", autoSummarize: true)
        XCTAssertEqual(cloudOn.cost, "約12円＋要約")
        XCTAssertEqual(cloudOn.notes.first?.text, "録音の音声データと、要約のための文章がGoogleのサーバーに送信されます")

        let off = TranscriptionMethodCard.onDevice(time: "未計測", autoSummarize: false)
        XCTAssertEqual(off.cost, "0円")
        XCTAssertEqual(off.notes.map(\.text), ["音声はiPhoneの外に出ません。終わるまでアプリを開いたままにしてください"])
        let cloudOff = TranscriptionMethodCard.cloud(cost: "約12円", autoSummarize: false)
        XCTAssertEqual(cloudOff.cost, "約12円")
        XCTAssertEqual(cloudOff.notes.first?.text, "録音の音声データがGoogleのサーバーに送信されます")
    }

    func testMimeType_followsAudioContent() {
        // FR-21：拡張子は常に.m4aのため、中身で判定する。
        let cases: [([UInt8], String)] = [
            (Array("RIFF".utf8), "audio/wav"), (Array("FORM".utf8), "audio/aiff"),
            (Array("ID3".utf8), "audio/mp3"), ([0xFF, 0xFB, 0x90, 0], "audio/mp3"),
            ([0xFF, 0xF1, 0x50, 0x80], "audio/aac"), ([0, 0, 0, 0x1C], "audio/mp4"), ([], "audio/mp4")
        ]
        for (bytes, expected) in cases {
            XCTAssertEqual(CloudTranscriptionService.mimeType(of: Data(bytes)), expected)
        }
    }

    func testGeminiResponse_blankTextIsNotAResult() throws {
        // FR-05・FR-17
        for (text, expected) in [(" \\n", nil), ("本文\\n", "本文")] as [(String, String?)] {
            let json = #"{"candidates":[{"content":{"parts":[{"text":""# + text + #""}]}}]}"#
            XCTAssertEqual(try JSONDecoder().decode(GeminiResponse.self, from: Data(json.utf8)).firstText, expected)
        }
    }

    @MainActor
    func testInitialize_sharesOneModelLoadAndAllowsRetry() async throws {
        var loads = 0
        let (defaults, documents) = try makeModelStorage()
        let service = TranscriptionService(defaults: defaults, documentsDirectory: documents, downloadModel: {
            loads += 1
            try await Task.sleep(nanoseconds: 50_000_000)
            throw URLError(.notConnectedToInternet)
        })

        // FR-00：起動時の準備と録音後の文字起こしが重なる状況。
        async let first: Void? = try? service.initialize()
        async let second: Void? = try? service.initialize()
        _ = await (first, second)
        XCTAssertEqual(loads, 1)
        XCTAssertFalse(service.isInitializing)

        try? await service.initialize()
        XCTAssertEqual(loads, 2)
        XCTAssertFalse(service.isModelReady)
    }

    @MainActor
    func testInitialize_usesSavedModelWithoutOverlay() async throws {
        // FR-00：2回目以降の起動。アプリの更新で書類フォルダの場所が変わった場合も含む。
        let (defaults, documents) = try makeModelStorage()
        var downloads = 0
        let makeService: @MainActor (URL) -> TranscriptionService = { documents in
            TranscriptionService(defaults: defaults, documentsDirectory: documents, downloadModel: {
                downloads += 1
                return try await TranscriptionService.openSavedModel(at: Self.modelFolder(in: documents))
            })
        }
        try await makeService(documents).initialize()
        XCTAssertEqual(downloads, 1)

        let moved = documents.deletingLastPathComponent().appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: documents, to: moved)
        let relaunched = makeService(moved)
        var overlay: [Bool] = []
        let observation = relaunched.$isInitializing.sink { overlay.append($0) }
        try await relaunched.initialize()
        observation.cancel()

        XCTAssertEqual(downloads, 1)
        XCTAssertFalse(overlay.contains(true))
        XCTAssertTrue(relaunched.isModelReady)
    }

    @MainActor
    func testInitialize_downloadsAgainWhenSavedModelIsIncomplete() async throws {
        // FR-00
        for missing in Self.modelFiles {
            let (defaults, documents) = try makeModelStorage()
            let folder = Self.modelFolder(in: documents)
            var downloads = 0
            let makeService: @MainActor () -> TranscriptionService = {
                TranscriptionService(defaults: defaults, documentsDirectory: documents, downloadModel: {
                    downloads += 1
                    return try await TranscriptionService.openSavedModel(at: folder)
                })
            }
            try await makeService().initialize()
            try FileManager.default.removeItem(at: folder.appendingPathComponent(missing))

            try await makeService().initialize()
            XCTAssertEqual(downloads, 2, missing)
        }
    }

    @MainActor
    func testInitialize_doesNotRememberFailedDownload() async throws {
        // FR-00：途中までのファイルが残っていても、完了していないモデルは使わない。
        let (defaults, documents) = try makeModelStorage()
        var downloads = 0
        for _ in 0..<2 {
            let service = TranscriptionService(defaults: defaults, documentsDirectory: documents, downloadModel: {
                downloads += 1
                throw URLError(.networkConnectionLost)
            })
            try? await service.initialize()
            XCTAssertFalse(service.isModelReady)
        }
        XCTAssertEqual(downloads, 2)
    }

    private static let modelFiles = ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"]

    private static func modelFolder(in documents: URL) -> URL {
        documents.appendingPathComponent("huggingface/models/test/whisper", isDirectory: true)
    }

    // 本物のモデルと設定には触れず、空のフォルダと専用のUserDefaultsを使う。
    private func makeModelStorage() throws -> (UserDefaults, URL) {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        for file in Self.modelFiles {
            try FileManager.default.createDirectory(
                at: Self.modelFolder(in: documents).appendingPathComponent(file), withIntermediateDirectories: true)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: root)
        }
        return (defaults, documents)
    }
}
