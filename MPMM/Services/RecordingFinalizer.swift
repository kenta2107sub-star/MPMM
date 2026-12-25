import AVFoundation

// MARK: - 録音の仕上げ（FR-02・FR-15）
//
// 録音中のファイルは、途中で終わっても読めるADTS（AACを目次なしで並べる形式）で書く。
// ADTSのままではAVAudioPlayerとAVURLAssetが長さを誤るため、録音が終わったら再圧縮せずにm4aへ直す。
// 名前は初めから.m4aのままなので、DBのfilePathや削除（FR-12）の処理は形式を意識しなくてよい。

enum RecordingFinalizer {
    static var workingDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("RecordingFinalizer", isDirectory: true)
    }

    // NF-02・FR-12：変換の途中で終了すると、音声の写しが一時フォルダに残る。
    // 進行中の変換を消さないよう、新しい録音を受け付ける前（MPMMApp.init）に呼ぶ。
    static func removeLeftovers() {
        try? FileManager.default.removeItem(at: workingDirectory)
    }

    // 変換できなかった場合は元のファイルを残し、次回起動時のfinalizeAllでやり直す。
    static func finalize(
        _ url: URL,
        convert: (URL, URL) async throws -> Void = Self.remux
    ) async {
        guard isADTS(url), !isPendingDeletion(url) else { return }
        let manager = FileManager.default
        let folder = workingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: folder) }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            // AVURLAssetは拡張子と中身が違うと開けないため、.aacの別名を付けて渡す。
            let source = folder.appendingPathComponent("source.aac")
            do { try manager.linkItem(at: url, to: source) } catch { try manager.copyItem(at: url, to: source) }
            var output = folder.appendingPathComponent("output.m4a")
            try await convert(source, output)

            let expected = try duration(of: source), actual = try duration(of: output)
            guard expected > 0, abs(expected - actual) < 0.5 else { throw CocoaError(.fileReadCorruptFile) }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try output.setResourceValues(values)
            try await replace(url, with: output)
        } catch {
            print("[RecordingFinalizer Error]: could not convert recording")
        }
    }

    // 異常終了などで変換できなかった録音を、起動時に直す。いま録音中のファイルには触れない。
    static func finalizeAll(in directory: URL, isRecording: @MainActor (URL) -> Bool) async {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "m4a" {
            guard await !isRecording(file) else { continue }
            await finalize(file)
        }
    }

    // FR-12：録音の削除もメインスレッドで行うため、確認と入れ替えの間に削除は入らない。
    // 確認しないと、変換中に削除された音声が元に戻る。
    @MainActor
    private static func replace(_ url: URL, with output: URL) throws {
        guard isADTS(url), !isPendingDeletion(url) else { return }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: output)
    }

    // FR-12：削除のやり直しは、記録したファイルと同じものだけを消す。入れ替えると別のファイルになり、消えずに残る。
    private static func isPendingDeletion(_ url: URL) -> Bool {
        guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return false }
        let marker = PendingRecordingDeletions(recordingsDirectory: url.deletingLastPathComponent()).markerURL(for: id)
        return FileManager.default.fileExists(atPath: marker.path)
    }

    private static func isADTS(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 2), head.count == 2 else { return false }
        // 同期ワード（12ビット）に続くlayerが0ならADTS。それ以外はMP3。
        return head[head.startIndex] == 0xFF && head[head.startIndex + 1] & 0xF6 == 0xF0
    }

    private static func duration(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }

    private static func remux(from source: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.fileWriteUnknown)
        }
        session.outputURL = output
        session.outputFileType = .m4a
        await session.export()
        guard session.status == .completed else { throw session.error ?? CocoaError(.fileWriteUnknown) }
    }
}
