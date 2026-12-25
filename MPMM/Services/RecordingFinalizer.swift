import AVFoundation

// MARK: - 録音の仕上げ（FR-02・FR-15）

enum RecordingFinalizer {
    static func finalize(
        _ url: URL,
        convert: (URL, URL) async throws -> Void = { _, _ in }
    ) async {
    }

    static func finalizeAll(in directory: URL, isRecording: @MainActor (URL) -> Bool) async {
    }
}
