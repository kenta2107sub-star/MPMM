import SwiftUI
import CoreData

// MARK: - NSManagedObject サブクラス

@objc(Recording)
public class Recording: NSManagedObject {
    @NSManaged public var id: UUID?
    @NSManaged public var title: String?
    @NSManaged public var filePath: String?
    @NSManaged public var duration: Double
    @NSManaged public var createdAt: Date?
    @NSManaged public var status: String?
    @NSManaged public var lastErrorDetail: String?
}

@objc(Transcription)
public class Transcription: NSManagedObject {
    @NSManaged public var id: UUID?
    @NSManaged public var recordingId: UUID?
    @NSManaged public var text: String?
    @NSManaged public var createdAt: Date?
    @NSManaged public var isEdited: Bool
}

@objc(Summary)
public class Summary: NSManagedObject {
    @NSManaged public var id: UUID?
    @NSManaged public var recordingId: UUID?
    @NSManaged public var text: String?
    @NSManaged public var createdAt: Date?
}

// MARK: - Recording 拡張

extension Recording: Identifiable {
    var statusEnum: RecordingStatus {
        RecordingStatus(rawValue: status ?? "idle") ?? .idle
    }

    var formattedDuration: String {
        let total = Int(duration)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%02d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%02d:%02d", m, s)
        }
    }

    var formattedCreatedAt: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return f.string(from: createdAt ?? Date())
    }
}

// MARK: - Transcription / Summary フェッチ用ヘルパー

extension Transcription {
    static func fetch(for recordingId: UUID, context: NSManagedObjectContext) -> Transcription? {
        let request = NSFetchRequest<Transcription>(entityName: "Transcription")
        request.predicate = NSPredicate(format: "recordingId == %@", recordingId as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }
}

extension Summary {
    static func fetch(for recordingId: UUID, context: NSManagedObjectContext) -> Summary? {
        let request = NSFetchRequest<Summary>(entityName: "Summary")
        request.predicate = NSPredicate(format: "recordingId == %@", recordingId as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }
}
