import XCTest
import CoreData
@testable import MPMM

final class RecordingRecoveryServiceTests: XCTestCase {

    private var context: NSManagedObjectContext!

    override func setUp() {
        super.setUp()
        context = PersistenceController(inMemory: true).viewContext
    }

    override func tearDown() {
        context = nil
        super.tearDown()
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

    func testRecover_transcribing_withNoTranscription_resetsToIdle() async {
        let recording = makeRecording(status: .transcribing)
        try? context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .idle)
    }

    func testRecover_transcribing_withSavedTranscription_resetsToTranscribed() async {
        let recording = makeRecording(status: .transcribing)
        makeTranscription(for: recording.id!, text: "文字起こし済みのテキスト")
        try? context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .transcribed)
    }

    func testRecover_summarizing_withNothingSaved_resetsToIdle() async {
        let recording = makeRecording(status: .summarizing)
        try? context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .idle)
    }

    func testRecover_summarizing_withTranscriptionOnly_resetsToTranscribed() async {
        let recording = makeRecording(status: .summarizing)
        makeTranscription(for: recording.id!, text: "文字起こし済みのテキスト")
        try? context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .transcribed)
    }

    func testRecover_summarizing_withSavedSummary_resetsToSummarized() async {
        let recording = makeRecording(status: .summarizing)
        makeTranscription(for: recording.id!, text: "文字起こし済みのテキスト")
        makeSummary(for: recording.id!, text: "要約済みのテキスト")
        try? context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .summarized)
    }

    func testRecover_nonStuckStatus_isUntouched() async {
        let recording = makeRecording(status: .transcribed)
        try? context.save()

        await RecordingRecoveryService.recoverStuckStatuses(context: context)

        XCTAssertEqual(recording.statusEnum, .transcribed)
    }
}
