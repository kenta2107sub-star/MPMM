import WatchConnectivity
import CoreData

@MainActor
class RecordingSyncService: NSObject, WCSessionDelegate {
    static let shared = RecordingSyncService()

    private override init() {
        super.init()
    }

    func activateSession() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if let error {
            print("[RecordingSyncService Error]: activation failed - \(error.localizedDescription)")
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    // MARK: - Watchからのファイル受信（FR-20処理フロー「iPhone側の受信」）
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // Apple公式仕様：このメソッドを抜けるとシステムが元ファイルを削除するため、同期的に移動する
        guard
            let metadata = file.metadata,
            let recordingIdString = metadata["recordingId"] as? String,
            let recordingId = UUID(uuidString: recordingIdString),
            let createdAtInterval = metadata["createdAt"] as? TimeInterval,
            let duration = metadata["duration"] as? Double,
            let title = metadata["title"] as? String
        else {
            print("[RecordingSyncService Error]: invalid metadata from Watch transfer")
            return
        }

        let recordingsDir = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        var destinationURL = recordingsDir.appendingPathComponent("\(recordingId.uuidString).m4a")

        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: file.fileURL, to: destinationURL)
        } catch {
            print("[RecordingSyncService Error]: failed to move file - \(error.localizedDescription)")
            return
        }

        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? destinationURL.setResourceValues(resourceValues)

        let finalURL = destinationURL
        let createdAt = Date(timeIntervalSince1970: createdAtInterval)

        Task { @MainActor in
            let context = PersistenceController.shared.viewContext
            await context.perform {
                let r = Recording(context: context)
                r.id = recordingId
                r.title = title
                r.filePath = finalURL.path
                r.duration = duration
                r.createdAt = createdAt
                r.status = RecordingStatus.idle.rawValue
                try? context.save()
            }
        }
    }
}
