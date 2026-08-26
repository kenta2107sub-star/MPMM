import Foundation
import CoreData

// MARK: - クラウド文字起こし完了後の自動要約（FR-18・起動時遅延実行）
//
// CloudTranscriptionServiceはFR-05を連鎖実行しない（要約リクエストがbackground URLSessionでは
// ないため、転送完了イベント内で連鎖実行するとアプリ終了時に要約だけ失敗する）。
// 代わりにアプリ起動時、"transcribed"かつ未要約の録音を検知してここで実行する。

enum AutoSummarizeService {
    static func summarizePendingTranscriptions(context: NSManagedObjectContext) async {
        let autoSummarize = UserDefaults.standard.object(forKey: "autoSummarize") as? Bool ?? true
        guard autoSummarize else { return }

        let targetIds: [UUID] = await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "status == %@", RecordingStatus.transcribed.rawValue)
            guard let recordings = try? context.fetch(req) else { return [] }
            return recordings.compactMap { recording -> UUID? in
                guard let id = recording.id else { return nil }
                let hasSummary = Summary.fetch(for: id, context: context)?.text?.isEmpty == false
                return hasSummary ? nil : id
            }
        }

        // レート制限を考慮し、並列実行せず1件ずつ順番に実行する
        for recordingId in targetIds {
            try? await SummarizationService.shared.summarize(recordingId: recordingId, context: context)
        }
    }
}
