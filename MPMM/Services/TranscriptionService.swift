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

    private init() {}

    // MARK: - 初期化（モデルのダウンロード・ロード）
    func initialize() async throws {
        guard !isModelReady else { return }
        isInitializing = true
        defer { isInitializing = false }
        whisperKit = try await WhisperKit(model: "openai_whisper-large-v3_turbo")
        isModelReady = true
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

        let recording: Recording? = await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
            req.fetchLimit = 1
            return (try? context.fetch(req))?.first
        }
        guard let recording else { return }

        let filePath = recording.filePath ?? ""
        guard FileManager.default.fileExists(atPath: filePath) else {
            print("[FR-04 Error]: File not found at \(filePath)")
            await context.perform {
                recording.status = RecordingStatus.error.rawValue
                try? context.save()
            }
            throw TranscriptionServiceError.fileNotFound(filePath)
        }

        await context.perform {
            recording.status = RecordingStatus.transcribing.rawValue
            try? context.save()
        }

        // NF-08：処理時間を計測し、FR-16の推定時間表示に使う実測係数として記録する
        let startTime = Date()

        let decodeOptions = DecodingOptions(language: "ja")
        let results = await whisperKit.transcribe(audioPaths: [filePath], decodeOptions: decodeOptions)
        let text = results.compactMap { $0 }.flatMap { $0 }.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)

        let elapsed = Date().timeIntervalSince(startTime)
        TranscriptionEstimator.recordOnDeviceSample(durationSeconds: recording.duration, elapsedSeconds: elapsed)

        if text.isEmpty {
            let error = NSError(domain: "WhisperKit", code: -1, userInfo: [NSLocalizedDescriptionKey: "文字起こし結果が空でした"])
            print("[WhisperKit Error]: \(error.localizedDescription)")
            await context.perform {
                recording.status = RecordingStatus.error.rawValue
                try? context.save()
            }
            throw TranscriptionServiceError.transcriptionFailed(error)
        }

        await context.perform {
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
            try? context.save()
        }
    }
}
