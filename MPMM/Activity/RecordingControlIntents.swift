import AppIntents
import ActivityKit
import CoreData

// MARK: - ライブアクティビティの操作App Intents（FR-19）
//
// メインアプリ・Widget Extensionの両ターゲットに追加すること。
// LiveActivityIntentに準拠することで、performはアプリ本体のプロセス内で実行される
// （Widget Extensionプロセスでは録音中のAVAudioRecorderインスタンスに到達できないため必須）。

struct ToggleRecordingPauseIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "一時停止/再開"

    @Parameter(title: "recordingId")
    var recordingId: String

    init() {}
    init(recordingId: String) { self.recordingId = recordingId }

    @MainActor
    func perform() async throws -> some IntentResult {
        // LiveActivityIntentのperformはアプリ本体プロセス内で実行される。
        // ただしこのファイル自体はWidget Extensionターゲットにもコンパイルされる（App Intentsの
        // 型解決のため）ため、アプリ本体にしか存在しない型への参照はAPP_TARGETフラグで区切る
        // （SWIFT_ACTIVE_COMPILATION_CONDITIONSでMPMMターゲットのみに設定。architecture.md参照）
        #if APP_TARGET
        let service = AudioRecorderService.shared
        guard let id = UUID(uuidString: recordingId), service.currentRecordingId == id else { return .result() }
        if service.isPaused {
            service.resumeRecording(recordingId: id)
        } else {
            service.pauseRecording(recordingId: id)
        }

        if let activity = Activity<RecordingActivityAttributes>.activities.first(where: { $0.attributes.recordingId == id.uuidString }) {
            var state = activity.content.state
            // 再開に失敗して状態が変わらなかった場合、停止中の時間を経過時間に足さない。
            guard state.isPaused != service.isPaused else { return .result() }
            if service.isPaused {
                state.pausedElapsedSeconds = Date().timeIntervalSince(state.effectiveStartDate)
            } else {
                state.effectiveStartDate = Date().addingTimeInterval(-state.pausedElapsedSeconds)
            }
            state.isPaused = service.isPaused
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
        #endif
        return .result()
    }
}

struct StopRecordingIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "停止"

    @Parameter(title: "recordingId")
    var recordingId: String

    init() {}
    init(recordingId: String) { self.recordingId = recordingId }

    @MainActor
    func perform() async throws -> some IntentResult {
        // ToggleRecordingPauseIntentと同じ理由でAPP_TARGETフラグを使う
        #if APP_TARGET
        guard let id = UUID(uuidString: recordingId) else { return .result() }
        if AudioRecorderService.shared.currentRecordingId == id {
            let context = PersistenceController.shared.viewContext
            await RecordingViewModel.stopRecordingFromLiveActivity(recordingId: id, context: context)
        }

        if let activity = Activity<RecordingActivityAttributes>.activities.first(where: { $0.attributes.recordingId == id.uuidString }) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        #endif
        return .result()
    }
}
