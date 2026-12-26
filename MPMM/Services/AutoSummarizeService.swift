import CoreData
import UIKit

// MARK: - 文字起こし完了後の自動要約（FR-18）
//
// "transcribed" かつ未要約の録音を、アプリが前面にある間に1件ずつ要約する。
// 起動時・アプリが前面に戻ったとき・前面でクラウド文字起こしが終わったとき・
// 詳細画面からのオンデバイス文字起こしが終わったときに呼ばれる。
// 前面にない間は始めない。途中でプロセスが止まって失敗し得るうえ、ロック中はAPIキーも読めない。

@MainActor
enum AutoSummarizeService {
    /// 起動時の復旧（FR-15）が終わるまでは始めない。復旧が「要約中」の録音を中断とみなして戻すため。
    static var didFinishLaunchRecovery = false
    private static var isRunning = false

    static func summarizePendingTranscriptions(
        context: NSManagedObjectContext,
        partialTranscripts: PartialTranscriptStore = .init(),
        canStart: @MainActor () -> Bool = {
            didFinishLaunchRecovery && UIApplication.shared.applicationState == .active
        },
        summarize: @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await SummarizationService.shared.summarize(recordingId: $0, context: $1)
        }
    ) async {
        // 実行中の処理が1件ごとに一覧を取り直すため、重ねて始めなくても後から増えた録音を拾える。
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        // APIキーを読めなかった録音は "transcribed" のまま残る。同じ回では繰り返さず、次に呼ばれたときに試す。
        var attempted: Set<UUID> = []
        while isEnabled, canStart(), let id = nextPendingId(excluding: attempted, partialTranscripts: partialTranscripts, context: context) {
            attempted.insert(id)
            try? await summarize(id, context)
        }
    }

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "autoSummarize") as? Bool ?? true
    }

    private static func nextPendingId(
        excluding attempted: Set<UUID>, partialTranscripts: PartialTranscriptStore, context: NSManagedObjectContext
    ) -> UUID? {
        context.performAndWait {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "status == %@", RecordingStatus.transcribed.rawValue)
            let recordings = (try? context.fetch(req)) ?? []
            return recordings.lazy.compactMap(\.id).first {
                // FR-17：途中までの文章には、知らないうちに料金をかけない。
                !attempted.contains($0) && !partialTranscripts.contains($0)
                    && Summary.fetch(for: $0, context: context)?.text?.isEmpty != false
            }
        }
    }
}
