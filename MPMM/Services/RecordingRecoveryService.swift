import AVFoundation
import CoreData

// MARK: - 中断された処理の復旧
//
// バックグラウンド実行猶予の切れ・OSによるプロセス終了が起きると、
// Core Data上の status が "transcribing"/"summarizing" のまま
// 取り残される（プロセスが再起動されても処理は再開されない）。
// アプリ起動時に一度だけ走査し、実データの有無に応じて
// ユーザーが再実行できる状態まで戻す。

enum RecordingRecoveryService {
    // uploadingRecordingIds：OSが送信を続けているクラウド文字起こし（FR-17）と、議事録だけの作成（FR-23）。中断ではないため対象から外す。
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
                case .summarizing where !uploadingRecordingIds.contains(id):
                    recording.status = hasSummary
                        ? RecordingStatus.summarized.rawValue
                        : (hasTranscription ? RecordingStatus.transcribed.rawValue : RecordingStatus.idle.rawValue)
                case .transcribing where !uploadingRecordingIds.contains(id):
                    recording.status = hasTranscription
                        ? RecordingStatus.transcribed.rawValue
                        : (hasSummary ? RecordingStatus.summarized.rawValue : RecordingStatus.idle.rawValue)
                default:
                    break
                }
            }
            try? context.save()
        }
    }

    // FR-15：録音中にアプリが終了すると停止処理（FR-02）を通らず、"recording" のまま残る。
    // いま録音中のものを中断と誤認しないよう、新しい録音を受け付ける前（MPMMApp.init）に同期で呼ぶ。
    static func recoverInterruptedRecordings(in context: NSManagedObjectContext) {
        context.performAndWait {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "status == %@", RecordingStatus.recording.rawValue)
            guard let interrupted = try? context.fetch(req), !interrupted.isEmpty else { return }

            for recording in interrupted {
                let duration = readableDuration(atPath: recording.audioFilePath)
                if duration > 0 {
                    recording.duration = duration
                    recording.status = RecordingStatus.idle.rawValue
                } else {
                    // 行と音声ファイルは消さず、不要かどうかはユーザーに任せる。
                    recording.status = RecordingStatus.error.rawValue
                    recording.lastErrorDetail = "録音中にアプリが終了したため、音声を読み込めませんでした。"
                }
            }
            try? context.save()
        }
    }

    // 録音中の形式（ADTS）は、閉じられていなくても書き出し済みの分を読める。
    // 以前の形式の閉じられていないm4aは開けないため、0を返す。
    private static func readableDuration(atPath path: String?) -> Double {
        guard let path, let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return 0 }
        return Double(file.length) / file.fileFormat.sampleRate
    }
}
