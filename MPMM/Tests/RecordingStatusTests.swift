import XCTest
import CoreData
@testable import MPMM

final class RecordingStatusTests: XCTestCase {

    private var context: NSManagedObjectContext!

    override func setUp() {
        super.setUp()
        context = PersistenceController(inMemory: true).viewContext
    }

    override func tearDown() {
        context = nil
        super.tearDown()
    }

    func testStatusEnum_nilStatus_fallsBackToIdle() {
        let recording = Recording(context: context)
        recording.status = nil

        XCTAssertEqual(recording.statusEnum, .idle)
    }

    func testStatusEnum_unknownRawValue_fallsBackToIdle() {
        let recording = Recording(context: context)
        recording.status = "unknown_status_value"

        XCTAssertEqual(recording.statusEnum, .idle)
    }

    func testStatusEnum_knownRawValues_mapCorrectly() {
        let recording = Recording(context: context)

        let cases: [(String, RecordingStatus)] = [
            ("recording", .recording),
            ("idle", .idle),
            ("transcribing", .transcribing),
            ("transcribed", .transcribed),
            ("summarizing", .summarizing),
            ("summarized", .summarized),
            ("error", .error),
        ]

        for (raw, expected) in cases {
            recording.status = raw
            XCTAssertEqual(recording.statusEnum, expected, "raw value \(raw) should map to \(expected)")
        }
    }

    func testLabel_isDefinedForAllCases() {
        for status in [RecordingStatus.recording, .idle, .transcribing, .transcribed, .summarizing, .summarized, .error] {
            XCTAssertFalse(status.label.isEmpty)
        }
    }
}
