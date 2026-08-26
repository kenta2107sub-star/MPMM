import Foundation
import CoreData
import AVFoundation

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

#if APP_TARGET
    // MARK: - 起動時の取り込み（FR-21処理フロー「メインアプリ側の取り込み」）
    static func importPendingFiles(context: NSManagedObjectContext) async {
        guard
            let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
        else { return }
        let pendingDir = containerURL.appendingPathComponent("PendingImports", isDirectory: true)
        guard
            let files = try? FileManager.default.contentsOfDirectory(at: pendingDir, includingPropertiesForKeys: nil),
            !files.isEmpty
        else { return }

        for fileURL in files {
            let asset = AVURLAsset(url: fileURL)
            let duration = (try? await asset.load(.duration))?.seconds ?? 0

            guard duration > 0 else {
                // FR-21 エラー①：音声データなし
                print("[PendingImportService Error]: invalid duration for \(fileURL.lastPathComponent)")
                try? FileManager.default.removeItem(at: fileURL)
                continue
            }

            let recordingId = UUID()
            let recordingsDir = FileManager.default
                .urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("recordings", isDirectory: true)
            try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
            let destinationURL = recordingsDir.appendingPathComponent("\(recordingId.uuidString).m4a")

            do {
                try FileManager.default.moveItem(at: fileURL, to: destinationURL)
            } catch {
                print("[PendingImportService Error]: failed to move file - \(error.localizedDescription)")
                continue
            }

            var mutableURL = destinationURL
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(resourceValues)
            let finalDuration = duration

            await context.perform {
                let r = Recording(context: context)
                r.id = recordingId
                r.title = Self.makeTitle()
                r.filePath = destinationURL.path
                r.duration = finalDuration
                r.createdAt = Date()
                r.status = RecordingStatus.idle.rawValue
                try? context.save()
            }
        }
    }
#endif

    private static func makeTitle() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return "インポート " + f.string(from: Date())
    }
}
