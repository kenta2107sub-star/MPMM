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
        let recordingsDir = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recordings", isDirectory: true)
        Self.receiveRecording(at: file.fileURL, metadata: file.metadata, in: recordingsDir) {
            PersistenceController.shared.viewContext
        }
    }

    nonisolated static func receiveRecording(
        at sourceURL: URL,
        metadata: [String: Any]?,
        in recordingsDir: URL,
        context makeContext: @escaping @MainActor () -> NSManagedObjectContext
    ) {
        guard
            let metadata,
            let recordingIdString = metadata["recordingId"] as? String,
            let recordingId = UUID(uuidString: recordingIdString),
            let createdAtInterval = metadata["createdAt"] as? TimeInterval,
            createdAtInterval.isFinite,
            let duration = metadata["duration"] as? Double,
            duration.isFinite, duration > 0,
            Int(exactly: duration.rounded(.towardZero)) != nil,
            let title = metadata["title"] as? String
        else {
            print("[RecordingSyncService Error]: invalid metadata from Watch transfer")
            return
        }

        var destinationURL = recordingsDir.appendingPathComponent("\(recordingId.uuidString).m4a")

        do {
            try FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
            // FR-20: コールバックが戻ると受信元が消えるため、ここで同期的に移動する。
            try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try? destinationURL.setResourceValues(resourceValues)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && error.code == NSFileWriteFileExistsError
            && (try? destinationURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            // 音声は保持し、前回DB保存に失敗していた場合も登録を再試行する。
        } catch {
            print("[RecordingSyncService Error]: failed to move file (\((error as NSError).code))")
            return
        }

        let finalURL = destinationURL
        let createdAt = Date(timeIntervalSince1970: createdAtInterval)

        // WCSessionの直列キューから受信順に渡し、同じコンテキストで検索と保存を行う。
        DispatchQueue.main.async {
            let context = makeContext()
            let request = NSFetchRequest<Recording>(entityName: "Recording")
            request.predicate = NSPredicate(format: "id == %@", recordingId as NSUUID)
            request.fetchLimit = 1

            do {
                guard try context.fetch(request).isEmpty,
                      FileManager.default.fileExists(atPath: finalURL.path) else { return }
                let recording = Recording(context: context)
                recording.id = recordingId
                recording.title = title
                recording.filePath = finalURL.path
                recording.duration = duration
                recording.createdAt = createdAt
                recording.status = RecordingStatus.idle.rawValue
                do {
                    try context.save()
                } catch {
                    context.delete(recording)
                    throw error
                }
            } catch {
                print("[RecordingSyncService Error]: failed to save recording (\((error as NSError).code))")
            }
        }
    }
}
