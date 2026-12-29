import Foundation
import CoreData
import UIKit
import WhisperKit

enum TranscriptionServiceError: Error {
    case modelNotReady
    case fileNotFound(String)
    case transcriptionFailed(Error)
}

@MainActor
class TranscriptionService: ObservableObject {
    static let shared = TranscriptionService()

    @Published var isModelReady: Bool = false
    @Published var isInitializing: Bool = false

    private var whisperKit: WhisperKit?
    private var initialization: Task<Void, Error>?
    private let defaults: UserDefaults
    private let documentsDirectory: URL
    private let downloadModel: @MainActor () async throws -> WhisperKit

    private static let modelName = "openai_whisper-large-v3_turbo"
    // モデルを変えたときに古い保存先を使わないよう、モデル名を含める。
    private static let modelFolderKey = "whisperModelFolder.\(modelName)"
    private static let requiredModelFiles = ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"]

    init(
        defaults: UserDefaults = .standard,
        documentsDirectory: URL = .documentsDirectory,
        downloadModel: @escaping @MainActor () async throws -> WhisperKit = {
            try await WhisperKit(model: TranscriptionService.modelName)
        }
    ) {
        self.defaults = defaults
        self.documentsDirectory = documentsDirectory
        self.downloadModel = downloadModel
    }

    // 保存済みのモデルを通信せずに使う。load: falseを付けないと、ここで約1GBの読み込みが始まる。
    // 読み込みは、最初の文字起こしのときにWhisperKitが行う。
    static func openSavedModel(at folder: URL) async throws -> WhisperKit {
        try await WhisperKit(modelFolder: folder.path, load: false)
    }

    // MARK: - 初期化（FR-00）
    func initialize() async throws {
        guard !isModelReady else { return }
        // FR-00：起動時の準備中に文字起こしが始まっても、約950MBのモデルを二重に読み込まず同じ処理の完了を待つ。
        if let initialization { return try await initialization.value }
        let task = Task {
            defer {
                isInitializing = false
                initialization = nil
            }
            if let folder = savedModelFolder() {
                whisperKit = try await Self.openSavedModel(at: folder)
            } else {
                // WhisperKit(model:)は保存済みでも配布元へ一覧を取りに行くため、待つ間は操作を止める。
                isInitializing = true
                let downloaded = try await downloadModel()
                rememberModelFolder(downloaded.modelFolder)
                whisperKit = downloaded
            }
            isModelReady = true
        }
        initialization = task
        try await task.value
    }

    private func savedModelFolder() -> URL? {
        guard let path = defaults.string(forKey: Self.modelFolderKey) else { return nil }
        let folder = documentsDirectory.appendingPathComponent(path, isDirectory: true)
        let isComplete = Self.requiredModelFiles.allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        return isComplete ? folder : nil
    }

    // アプリの更新で書類フォルダの絶対パスが変わるため、書類フォルダからの相対パスで覚える。
    private func rememberModelFolder(_ folder: URL?) {
        let base = documentsDirectory.path + "/"
        guard let path = folder?.path, path.hasPrefix(base) else { return }
        defaults.set(String(path.dropFirst(base.count)), forKey: Self.modelFolderKey)
    }

    // MARK: - 文字起こし実行（FR-04）
    func transcribe(recordingId: UUID, context: NSManagedObjectContext) async throws {
        if !isModelReady { try await initialize() }
        guard let whisperKit else {
            throw TranscriptionServiceError.modelNotReady
        }

        // バックグラウンド処理時間をiOSにリクエスト（最大約3分）
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "MPMM.transcription") {
            UIApplication.shared.endBackgroundTask(bgTask)
        }
        defer { UIApplication.shared.endBackgroundTask(bgTask) }

        let input: (objectID: NSManagedObjectID, filePath: String, duration: Double)? = try await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
            req.fetchLimit = 1
            guard let recording = try context.fetch(req).first else { return nil }
            let filePath = recording.audioFilePath ?? ""
            guard FileManager.default.fileExists(atPath: filePath) else {
                recording.failTranscription("音声ファイルが見つかりません。", in: context)
                try? context.save()
                throw TranscriptionServiceError.fileNotFound(filePath)
            }
            recording.status = RecordingStatus.transcribing.rawValue
            recording.lastErrorDetail = nil
            try context.save()
            return (recording.objectID, filePath, recording.duration)
        }
        guard let input else { return }

        // NF-08：処理時間を計測し、FR-16の推定時間表示に使う実測係数として記録する
        let startTime = Date()

        // FR-22：進み具合を画面に出す。
        let tracker = ProcessingProgressTracker.shared
        tracker.startOnDevice(
            recordingId, expectedSeconds: TranscriptionEstimator.estimateOnDeviceSeconds(forDurationSeconds: input.duration)
        )
        let watching = tracker.watchOnDevice(recordingId, whisperKit.progress)
        defer {
            watching.cancel()
            tracker.finishOnDevice(recordingId)
        }

        let decodeOptions = DecodingOptions(language: "ja")
        let results = await whisperKit.transcribe(audioPaths: [input.filePath], decodeOptions: decodeOptions)
        let text = results.compactMap { $0 }.flatMap { $0 }.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)

        let elapsed = Date().timeIntervalSince(startTime)
        let saved = try await Self.saveResult(text, for: input.objectID, context: context)
        guard saved else { return }

        TranscriptionEstimator.recordOnDeviceSample(durationSeconds: input.duration, elapsedSeconds: elapsed)

        if text.isEmpty {
            let error = NSError(domain: "WhisperKit", code: -1, userInfo: [NSLocalizedDescriptionKey: "文字起こし結果が空でした"])
            print("[WhisperKit Error]: \(error.localizedDescription)")
            throw TranscriptionServiceError.transcriptionFailed(error)
        }
    }

    // FR-04 / FR-12：処理中に削除された録音へ、結果やエラー状態を保存しない。
    static func saveResult(
        _ text: String, for recordingObjectID: NSManagedObjectID, context: NSManagedObjectContext,
        partialTranscripts: PartialTranscriptStore = .init()
    ) async throws -> Bool {
        try await context.perform {
            let request = NSFetchRequest<Recording>(entityName: "Recording")
            request.predicate = NSPredicate(format: "SELF == %@", recordingObjectID)
            request.fetchLimit = 1
            guard let recording = try context.fetch(request).first,
                  let recordingId = recording.id else { return false }

            if text.isEmpty {
                recording.failTranscription("文字起こしに失敗しました。もう一度試してください。", in: context)
                try context.save()
                return true
            }
            if let existing = Transcription.fetch(for: recordingId, context: context) {
                existing.text = text
                existing.isEdited = false
                existing.createdAt = Date()
            } else {
                let t = Transcription(context: context)
                t.id = UUID()
                t.recordingId = recordingId
                t.text = text
                t.createdAt = Date()
                t.isEdited = false
            }
            recording.status = RecordingStatus.transcribed.rawValue
            recording.lastErrorDetail = nil
            try context.save()
            partialTranscripts.set(false, for: recordingId)
            return true
        }
    }
}
