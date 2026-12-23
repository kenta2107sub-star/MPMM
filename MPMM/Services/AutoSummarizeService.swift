import Foundation
import CoreData

// MARK: - クラウド文字起こし完了後の自動要約（FR-18・起動時遅延実行）
//
// CloudTranscriptionServiceはアプリがアクティブで自動要約が有効なときにFR-05を連鎖実行する。
// アプリ起動時は、連鎖実行されなかった録音を含む "transcribed" かつ未要約の録音を処理する。

enum AutoSummarizeService {
    @MainActor
    static func summarizePendingTranscriptions(
        context: NSManagedObjectContext,
        summarize: @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await SummarizationService.shared.summarize(recordingId: $0, context: $1)
        }
    ) async {
        guard isEnabled else { return }

        let targets: [Recording] = await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "status == %@", RecordingStatus.transcribed.rawValue)
            return (try? context.fetch(req)) ?? []
        }

        // 順次実行でレート制限に配慮し、各件の開始直前にFR-10の設定を確認する。
        for recording in targets {
            guard isEnabled else { return }
            // 前の録音を待つ間に手動で要約・削除された録音は、二重に要約しない。
            let id = await context.perform { idNeedingSummary(recording, context: context) }
            guard let id else { continue }
            try? await summarize(id, context)
        }
    }

    private static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "autoSummarize") as? Bool ?? true
    }

    private static func idNeedingSummary(_ recording: Recording, context: NSManagedObjectContext) -> UUID? {
        guard !recording.isDeleted, recording.managedObjectContext != nil,
              recording.statusEnum == .transcribed, let id = recording.id,
              Summary.fetch(for: id, context: context)?.text?.isEmpty != false else { return nil }
        return id
    }
}
