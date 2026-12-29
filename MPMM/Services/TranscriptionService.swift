import Foundation
import CoreData
import UIKit
import WhisperKit

enum TranscriptionServiceError: Error {
    case modelNotReady
    case fileNotFound(String)
    case transcriptionFailed(Error)
}

struct OnDeviceResult: Sendable {
    let text: String
    let elapsedSeconds: Double
}

/// 途中で止められる、オンデバイスの文字起こし（FR-04）。
@MainActor
final class OnDeviceJobs {
    private var running: [UUID: (token: UUID, task: Task<OnDeviceResult, Never>)] = [:]
    private var stopping: [UUID: Task<OnDeviceResult, Never>] = [:]
    private let keepAwake: @MainActor (Bool) -> Void

    init(keepAwake: @escaping @MainActor (Bool) -> Void) { self.keepAwake = keepAwake }

    /// 止められたらCancellationErrorを投げる。戻った後は、もう止められない。
    func run(_ id: UUID, _ work: @escaping @MainActor () async -> OnDeviceResult) async throws -> OnDeviceResult {
        // WhisperKitは止める指示を約30秒分の区切りで確かめる。終わりきる前に次を始めると、進み具合の値が混ざる。
        let previous = Array(stopping.values)
        let token = UUID()
        let task = Task {
            for task in previous { _ = await task.value }
            return Task.isCancelled ? OnDeviceResult(text: "", elapsedSeconds: 0) : await work()
        }
        running[id] = (token, task)
        keepAwake(true)

        let result = await task.value
        stopping[token] = nil
        guard running[id]?.token == token else { throw CancellationError() }
        running[id] = nil
        keepAwake(!running.isEmpty)
        return result
    }

    func stop(_ id: UUID) -> Bool {
        guard let job = running.removeValue(forKey: id) else { return false }
        job.task.cancel()
        stopping[job.token] = job.task
        keepAwake(!running.isEmpty)
        return true
    }
}

@MainActor
class TranscriptionService: ObservableObject {
    static let shared = TranscriptionService()

    @Published var isModelReady: Bool = false
    @Published var isInitializing: Bool = false

    private var whisperKit: WhisperKit?
    private var initialization: Task<Void, Error>?
    // 画面が自動でロックされると処理が止まるため、処理中だけ防ぐ（FR-04）。
    private let jobs = OnDeviceJobs { UIApplication.shared.isIdleTimerDisabled = $0 }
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

        let minutesOnly = MinutesOnlyStore(defaults: defaults)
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
            minutesOnly.set(false, for: recordingId)
            recording.status = RecordingStatus.transcribing.rawValue
            recording.lastErrorDetail = nil
            try context.save()
            return (recording.objectID, filePath, recording.duration)
        }
        guard let input else { return }

        // 止められた文字起こしは、ここでCancellationErrorになる。結果もエラーも保存しない。
        let result = try await jobs.run(recordingId) {
            await Self.decode(input.filePath, durationSeconds: input.duration, recordingId: recordingId, with: whisperKit)
        }
        let text = result.text
        let saved = try await Self.saveResult(text, for: input.objectID, context: context)
        guard saved else { return }

        TranscriptionEstimator.recordOnDeviceSample(durationSeconds: input.duration, elapsedSeconds: result.elapsedSeconds)

        if text.isEmpty {
            let error = NSError(domain: "WhisperKit", code: -1, userInfo: [NSLocalizedDescriptionKey: "文字起こし結果が空でした"])
            print("[WhisperKit Error]: \(error.localizedDescription)")
            throw TranscriptionServiceError.transcriptionFailed(error)
        }
    }

    private static func decode(
        _ filePath: String, durationSeconds: Double, recordingId: UUID, with whisperKit: WhisperKit
    ) async -> OnDeviceResult {
        // NF-08：処理時間を計測し、FR-16の推定時間表示に使う実測係数として記録する
        let startTime = Date()

        // FR-22：進み具合を画面に出す。
        let tracker = ProcessingProgressTracker.shared
        tracker.startOnDevice(
            recordingId, durationSeconds: durationSeconds,
            expectedSeconds: TranscriptionEstimator.estimateOnDeviceSeconds(forDurationSeconds: durationSeconds)
        )
        let progress = whisperKit.progress
        let start = progress.fractionCompleted
        let watching = tracker.watchOnDevice(recordingId, progress, startingAt: start)
        defer {
            watching.cancel()
            tracker.finishOnDevice(recordingId)
        }

        // 30秒の区間の途中でも、時刻のトークンが出るたびに位置を伝える。必ずnilを返す。
        // falseで止める方法は、WhisperKit 0.9.4が別々のスレッドから同じ辞書を書き換えるため使わない。
        let timeTokenBegin = { [weak whisperKit] in whisperKit?.tokenizer?.specialTokens.timeTokenBegin }
        let results = await whisperKit.transcribe(
            audioPaths: [filePath], decodeOptions: DecodingOptions(language: "ja"),
            callback: { update in
                guard let token = update.tokens.last, let begin = timeTokenBegin(), token > begin else { return nil }
                let windowStart = progress.fractionCompleted - start
                let seconds = Double(token - begin) * Double(WhisperKit.secondsPerTimeToken)
                Task { @MainActor in tracker.observeOnDeviceWindow(recordingId, from: windowStart, seconds: seconds) }
                return nil
            }
        )
        let text = results.compactMap { $0 }.flatMap { $0 }.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return OnDeviceResult(text: text, elapsedSeconds: Date().timeIntervalSince(startTime))
    }

    /// FR-04：クラウドへ切り替えるために止める。もう終わっていて止められなければfalse。
    func stop(recordingId: UUID) -> Bool {
        guard jobs.stop(recordingId) else { return false }
        ProcessingProgressTracker.shared.finishOnDevice(recordingId)
        return true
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
