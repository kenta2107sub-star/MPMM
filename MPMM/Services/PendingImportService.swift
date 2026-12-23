import Foundation
import CoreData
import AVFoundation
import Darwin

// MARK: - 共有シート経由でのインポート（FR-21）
//
// Share Extension（MPMMShareExtension）がApp Group共有コンテナの
// PendingImports/へ音声ファイルを一時保存する。ここではアプリ起動時に
// そのフォルダをスキャンし、Core DataへRecordingエンティティとして取り込む。
// RecordingRecoveryService.swift（FR-15）と同じ「起動時に一度だけ復旧する」パターン。

enum PendingImportService {
    // Share Extension（ShareViewController.swift）とApp Group識別子を共有するため、
    // このファイルは両ターゲットに所属する。ただしimportPendingFiles(context:)はRecording等
    // メインアプリにしか存在しない型を参照するため#if APP_TARGETで区切る
    // （MPMMターゲットのSWIFT_ACTIVE_COMPILATION_CONDITIONSにのみAPP_TARGETを追加済み。
    // Watchアプリ・RecordingControlIntents.swiftと同じパターン）
    static let appGroupIdentifier = "group.com.hoshikenta.MPMM"

    // FR-21：共有先にはコピーが完了した音声だけを公開する。
    static func enqueue(_ source: URL, in container: URL) throws {
        let manager = FileManager.default
        var directory = container.appendingPathComponent("PendingImports", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        let destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        try moveAtomically(source, to: destination)
    }

    // FR-21：同じボリュームの完成済みファイルを公開する。別ボリュームへのコピーにフォールバックしない。
    private static func moveAtomically(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

#if APP_TARGET
    static func importPendingFiles(context: NSManagedObjectContext) async {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else { return }
        let recordings = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recordings", isDirectory: true)
        await importPendingFiles(context: context, pendingDir: container.appendingPathComponent("PendingImports"), recordingsDir: recordings)
    }

    static func importPendingFiles(
        context: NSManagedObjectContext,
        pendingDir: URL,
        recordingsDir: URL,
        loadAudioMetadata: (AVURLAsset) async throws -> (duration: Double, hasAudio: Bool) = Self.audioMetadata
    ) async {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: pendingDir, includingPropertiesForKeys: nil) else { return }
        let ids = Set(files.filter { ["m4a", "importing"].contains($0.pathExtension) }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
        for id in ids {
            let queued = pendingDir.appendingPathComponent(id.uuidString).appendingPathExtension("m4a")
            let marker = queued.deletingPathExtension().appendingPathExtension("importing")
            let destination = recordingsDir.appendingPathComponent(queued.lastPathComponent)
            do {
                let queuedAudio = try exists(queued)
                let source = queuedAudio ? queued : destination
                if !queuedAudio {
                    guard try exists(marker) else { continue }
                    guard try exists(destination) else {
                        try manager.removeItem(at: marker)
                        continue
                    }
                }
                guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let asset = AVURLAsset(url: source)
                let metadata: (duration: Double, hasAudio: Bool)?
                do {
                    metadata = try await loadAudioMetadata(asset)
                } catch where isPermanentMediaError(error) {
                    metadata = nil
                }
                guard let (duration, hasAudio) = metadata, duration > 0, duration < Double(Int.max), hasAudio else {
                    if queuedAudio { try manager.removeItem(at: queued) }
                    continue
                }
                try await context.perform {
                    let request = NSFetchRequest<Recording>(entityName: "Recording")
                    request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
                    request.fetchLimit = 1
                    if try context.count(for: request) == 0 {
                        if try exists(queued) {
                            var directory = recordingsDir
                            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                            var attributes = URLResourceValues()
                            attributes.isExcludedFromBackup = true
                            try directory.setResourceValues(attributes)
                            try Data().write(to: marker)
                            try moveAtomically(queued, to: destination)
                        } else {
                            // FR-21：移動後にDB保存が中断した場合のみ再開。並行処理・削除後の古い結果は破棄する。
                            guard try exists(marker), try exists(destination) else { return }
                            let deletion = PendingRecordingDeletions(recordingsDirectory: recordingsDir).markerURL(for: id)
                            guard try !exists(deletion) else { return }
                        }
                        let recording = Recording(context: context)
                        recording.id = id
                        recording.title = makeTitle()
                        recording.filePath = destination.path
                        recording.duration = duration
                        recording.createdAt = Date()
                        recording.status = RecordingStatus.idle.rawValue
                        do { try context.save() }
                        catch {
                            context.delete(recording)
                            throw error
                        }
                    } else if try exists(queued), try exists(destination) {
                        // 以前の処理でDB登録後に残ったキュー項目も消費する。
                        try manager.removeItem(at: queued)
                    }
                    if try exists(marker) { try manager.removeItem(at: marker) }
                }
            } catch {
                // FR-21：一時障害や原因不明の失敗は次回起動で再試行する。
                print("[PendingImportService Error]: could not finish import")
            }
        }
    }

    // FR-21：キューの音声は中身がWAV・AIFF・CAFでも拡張子が.m4aになり、AVURLAssetは不一致を理由に開けない。
    // 内容で形式を判定するAVAudioFileで確認し直し、再生・文字起こしできる音声を破棄しない。
    static func audioMetadata(of asset: AVURLAsset) async throws -> (duration: Double, hasAudio: Bool) {
        do {
            let duration = try await asset.load(.duration).seconds
            let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
            return (duration, hasAudio)
        } catch {
            guard let file = try? AVAudioFile(forReading: asset.url) else { throw error }
            return (Double(file.length) / file.processingFormat.sampleRate, true)
        }
    }

    private static func isPermanentMediaError(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == AVFoundationErrorDomain else { return false }
        switch AVError.Code(rawValue: error.code) {
        case .invalidSourceMedia, .fileFormatNotRecognized, .fileFailedToParse,
             .failedToParse, .undecodableMediaData, .formatUnsupported:
            return true
        default:
            return false
        }
    }

    private static func exists(_ url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) {
            return false
        }
    }

    private static func makeTitle() -> String {
        "インポート " + DateFormatter.recordingTimestamp.string(from: Date())
    }
#endif
}
