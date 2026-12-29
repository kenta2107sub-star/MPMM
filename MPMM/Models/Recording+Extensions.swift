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
    // FR-04・FR-06・FR-17：再生・文字起こしで使う、現在有効な音声ファイルのパス。
    var audioFilePath: String? {
        filePath.map { RecordingFileLocation.currentPath(for: $0) }
    }

    // FR-12：読み取りに失敗したときは、送信を誤って止めないよう「削除済み」とみなさない。
    static func wasDeleted(_ id: UUID, in context: NSManagedObjectContext) -> Bool {
        let request = NSFetchRequest<Recording>(entityName: "Recording")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        return (try? context.count(for: request)) == 0
    }

    // FR-04・FR-17：やり直しの失敗では、今ある文章を「文字起こし済み」のまま残す。
    // 「エラー」にすると、要約の失敗と見分けられない。
    func failTranscription(_ detail: String, in context: NSManagedObjectContext) {
        let text = id.flatMap { Transcription.fetch(for: $0, context: context)?.text }
        status = (text?.isEmpty == false ? RecordingStatus.transcribed : .error).rawValue
        lastErrorDetail = detail
    }

    // FR-05・FR-23：作り直しの失敗では、今の要約をそのまま読めるよう「要約済み」に戻す。
    func failSummary(_ detail: String, in context: NSManagedObjectContext) {
        let text = id.flatMap { Summary.fetch(for: $0, context: context)?.text }
        status = (text?.isEmpty == false ? RecordingStatus.summarized : .error).rawValue
        lastErrorDetail = detail
    }

    func finishSummary(_ text: String, in context: NSManagedObjectContext) {
        guard let id else { return }
        let summary = Summary.fetch(for: id, context: context) ?? {
            let new = Summary(context: context)
            new.id = UUID()
            new.recordingId = id
            return new
        }()
        summary.text = text
        summary.createdAt = Date()
        status = RecordingStatus.summarized.rawValue
        lastErrorDetail = nil
    }

    // FR-12：派生データは論理外部キーで結び付いているため、同じIDの全件を削除する。
    func deleteWithAssociatedData(
        in context: NSManagedObjectContext,
        pendingDeletions: PendingRecordingDeletions = .init()
    ) throws {
        var associatedObjects: [NSManagedObject] = []
        if let id {
            for entityName in ["Summary", "Transcription"] {
                let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
                request.predicate = NSPredicate(format: "recordingId == %@", id as CVarArg)
                associatedObjects.append(contentsOf: try context.fetch(request))
            }
        }

        // 削除のrollbackに、以前からある編集を巻き込まない。
        if context.hasChanges { try context.save() }

        let marker = try pendingDeletions.prepare(for: filePath)
        let previousUndoManager = context.undoManager
        let deletionUndo = UndoManager()
        deletionUndo.groupsByEvent = false
        context.undoManager = deletionUndo
        defer { context.undoManager = previousUndoManager }

        deletionUndo.beginUndoGrouping()
        for object in associatedObjects { context.delete(object) }
        context.delete(self)
        context.processPendingChanges()
        deletionUndo.endUndoGrouping()
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        // DB保存の成功まで音声を保持し、音声を消せなければ同じDB行を復元する。
        guard let marker else { return }
        do {
            try pendingDeletions.removeUnreferencedAudio(for: marker, in: context)
        } catch {
            deletionUndo.undo()
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
            throw error
        }
        do {
            try pendingDeletions.removeMarker(marker)
        } catch {
            print("[FR-12] Pending recording deletion marker cleanup will be retried")
        }
    }

    var statusEnum: RecordingStatus {
        RecordingStatus(rawValue: status ?? "idle") ?? .idle
    }

    // FR-03：一覧で時刻と並べても長さと分かるよう、「:」ではなく単位を付ける。
    var formattedDuration: String {
        let total = Int(duration), h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return "\(h)時間" + (m > 0 ? "\(m)分" : "") }
        if m > 0 { return "\(m)分" + (s > 0 ? "\(s)秒" : "") }
        return "\(s)秒"
    }

    var formattedCreatedAt: String {
        DateFormatter.recordingTimestamp.string(from: createdAt ?? Date())
    }
}

extension DateFormatter {
    // FR-01・FR-21：端末の暦が和暦でも「yyyy」を西暦で出力する。
    static let recordingTimestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }()
}

// MARK: - 音声ファイルの場所

enum RecordingFileLocation {
    static var recordingsDirectory: URL {
        URL.documentsDirectory.appendingPathComponent("recordings", isDirectory: true)
    }

    // アプリの更新・再インストールでコンテナの絶対パスが変わると、DBのfilePathは古い場所を指したままになる。
    // 記録された場所に音声がなければ、現在のrecordingsにある同名の音声を使う。
    static func currentPath(
        for storedPath: String,
        in recordingsDirectory: URL = Self.recordingsDirectory,
        fileManager: FileManager = .default
    ) -> String {
        guard !storedPath.isEmpty, !fileManager.fileExists(atPath: storedPath) else { return storedPath }
        let moved = recordingsDirectory.appendingPathComponent(URL(fileURLWithPath: storedPath).lastPathComponent)
        return fileManager.fileExists(atPath: moved.path) ? moved.path : storedPath
    }
}

// MARK: - 中断された録音削除の再開（FR-12）

struct PendingRecordingDeletions {
    private let recordingsDirectory: URL
    private let fileManager: FileManager

    init(
        recordingsDirectory: URL = RecordingFileLocation.recordingsDirectory,
        fileManager: FileManager = .default
    ) {
        self.recordingsDirectory = recordingsDirectory.standardizedFileURL
        self.fileManager = fileManager
    }

    private var markerDirectory: URL {
        recordingsDirectory.appendingPathComponent(".pending-deletions", isDirectory: true)
    }

    func markerURL(for id: UUID) -> URL {
        markerDirectory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    // 同じ名前で新しい音声が作成された場合に、以前のマーカーで削除しない。
    private struct FileIdentity: Codable, Equatable {
        let volume: UInt64
        let inode: UInt64
        let createdAt: Date
    }

    func prepare(for path: String?) throws -> URL? {
        guard let path, !path.isEmpty else { return nil }
        let currentPath = RecordingFileLocation.currentPath(for: path, in: recordingsDirectory, fileManager: fileManager)
        let audio = URL(fileURLWithPath: currentPath).standardizedFileURL
        guard let identity = try fileIdentity(at: audio) else { return nil }
        let id = audio.deletingPathExtension().lastPathComponent
        guard audio.deletingLastPathComponent().resolvingSymlinksInPath().path == recordingsDirectory.resolvingSymlinksInPath().path,
              let uuid = UUID(uuidString: id), audio.lastPathComponent == "\(uuid.uuidString).m4a" else {
            throw CocoaError(.fileWriteInvalidFileName)
        }

        // DBより先に記録する。保存前に終了しても、DBの参照が音声を保護する。
        try fileManager.createDirectory(at: markerDirectory, withIntermediateDirectories: true)
        let marker = markerURL(for: uuid)
        try JSONEncoder().encode(identity).write(to: marker, options: .atomic)
        return marker
    }

    func recover(in context: NSManagedObjectContext) {
        let markers: [URL]
        do {
            markers = try fileManager.contentsOfDirectory(at: markerDirectory, includingPropertiesForKeys: [.isRegularFileKey])
        } catch let error where isMissingFile(error) {
            return
        } catch {
            print("[FR-12] Could not open pending recording deletions")
            return
        }

        for marker in markers {
            guard let id = UUID(uuidString: marker.deletingPathExtension().lastPathComponent),
                  marker.lastPathComponent == markerURL(for: id).lastPathComponent else { continue }
            do {
                guard try marker.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                try removeUnreferencedAudio(for: marker, in: context)
                try removeMarker(marker)
            } catch {
                print("[FR-12] Pending recording deletion will be retried")
            }
        }
    }

    fileprivate func removeUnreferencedAudio(for marker: URL, in context: NSManagedObjectContext) throws {
        guard marker.pathExtension == "json",
              let id = UUID(uuidString: marker.deletingPathExtension().lastPathComponent) else { return }
        let audio = recordingsDirectory.appendingPathComponent("\(id.uuidString).m4a")
        let request = NSFetchRequest<Recording>(entityName: "Recording")
        request.predicate = NSPredicate(
            format: "id == %@ OR filePath ==[c] %@ OR filePath ==[c] %@",
            id as CVarArg, audio.path, audio.resolvingSymlinksInPath().path
        )
        request.fetchLimit = 1
        guard try context.fetch(request).isEmpty else { return }

        let markedIdentity = try JSONDecoder().decode(FileIdentity.self, from: Data(contentsOf: marker))
        guard try fileIdentity(at: audio) == markedIdentity else { return }
        try removeIfPresent(audio)
    }

    fileprivate func removeMarker(_ marker: URL) throws {
        try removeIfPresent(marker)
    }

    private func fileIdentity(at url: URL) throws -> FileIdentity? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try fileManager.attributesOfItem(atPath: url.path)
        } catch let error where isMissingFile(error) {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let createdAt = attributes[.creationDate] as? Date else {
            throw CocoaError(.fileReadUnknown)
        }
        return FileIdentity(volume: volume.uint64Value, inode: inode.uint64Value, createdAt: createdAt)
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try fileManager.removeItem(atPath: url.path)
        } catch let error where isMissingFile(error) {
            // 前回の処理で既に削除されている場合も完了とする。
        }
    }

    private func isMissingFile(_ error: Error) -> Bool {
        let cocoa = error as NSError
        return cocoa.domain == NSCocoaErrorDomain
            && (cocoa.code == NSFileNoSuchFileError || cocoa.code == NSFileReadNoSuchFileError)
    }
}

// MARK: - 途中までの文字起こしの印（FR-17）
//
// Geminiの返事が途中で切れた録音のID。Core Dataの形は変えず、SummaryFormatStoreと同じくUserDefaultsに置く。

struct PartialTranscriptStore: RecordingMarkStore {
    static let key = "partialTranscripts"
    var defaults = UserDefaults.standard
}

/// 最後に「議事録だけ」で処理した録音（FR-23）。
/// 送信の結果はアプリの再起動後にも届くため、要約として保存するか、失敗をどこに出すかをこの印で決める。
struct MinutesOnlyStore: RecordingMarkStore {
    static let key = "minutesOnlyRecordings"
    var defaults = UserDefaults.standard
}

protocol RecordingMarkStore {
    static var key: String { get }
    var defaults: UserDefaults { get }
}

extension RecordingMarkStore {
    private var ids: Set<String> { Set(defaults.stringArray(forKey: Self.key) ?? []) }

    func contains(_ recordingId: UUID?) -> Bool {
        recordingId.map { ids.contains($0.uuidString) } ?? false
    }

    func set(_ isMarked: Bool, for recordingId: UUID) {
        guard contains(recordingId) != isMarked else { return }
        defaults.set(Array(ids.symmetricDifference([recordingId.uuidString])), forKey: Self.key)
    }

    // 録音を読み取れなかったときは、残っている録音の印まで消さないよう何もしない。
    func removeDeletedRecordings(context: NSManagedObjectContext) {
        guard !ids.isEmpty,
              let recordings = try? context.fetch(NSFetchRequest<Recording>(entityName: "Recording")) else { return }
        defaults.set(Array(ids.intersection(recordings.compactMap { $0.id?.uuidString })), forKey: Self.key)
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
