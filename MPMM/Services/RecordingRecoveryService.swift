import Foundation
import CoreData

// MARK: - 中断された処理の復旧
//
// バックグラウンド実行猶予の切れ・OSによるプロセス終了が起きると、
// Core Data上の status が "transcribing"/"summarizing" のまま
// 取り残される（プロセスが再起動されても処理は再開されない）。
// アプリ起動時に一度だけ走査し、実データの有無に応じて
// ユーザーが再実行できる状態まで戻す。

enum RecordingRecoveryService {
    // uploadingRecordingIds：OSが送信を続けているクラウド文字起こし（FR-17）。中断ではないため対象から外す。
    // 未処理に戻すと、結果の到着前に再実行できてしまい、同じ音声に二重に課金される。
    static func recoverStuckStatuses(
        context: NSManagedObjectContext, uploadingRecordingIds: Set<UUID> = []
    ) async {
        await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(
                format: "status == %@ OR status == %@",
                RecordingStatus.transcribing.rawValue,
                RecordingStatus.summarizing.rawValue
            )
            guard let stuckRecordings = try? context.fetch(req), !stuckRecordings.isEmpty else { return }

            for recording in stuckRecordings {
                guard let id = recording.id else { continue }
                let hasTranscription = Transcription.fetch(for: id, context: context)?.text?.isEmpty == false
                let hasSummary = Summary.fetch(for: id, context: context)?.text?.isEmpty == false

                switch recording.statusEnum {
                case .summarizing:
                    recording.status = hasSummary
                        ? RecordingStatus.summarized.rawValue
                        : (hasTranscription ? RecordingStatus.transcribed.rawValue : RecordingStatus.idle.rawValue)
                case .transcribing where !uploadingRecordingIds.contains(id):
                    recording.status = hasTranscription
                        ? RecordingStatus.transcribed.rawValue
                        : RecordingStatus.idle.rawValue
                default:
                    break
                }
            }
            try? context.save()
        }
    }
}
