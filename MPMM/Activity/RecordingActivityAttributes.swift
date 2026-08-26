import ActivityKit
import Foundation

// MARK: - ライブアクティビティのAttributes/ContentState定義（FR-19）
//
// メインアプリ・Widget Extensionの両ターゲットに追加すること。
// LiveActivityIntentのperformをアプリ本体プロセスで実行させるため、
// 型定義を両プロセスが持つ必要がある。

struct RecordingActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        // 一時停止していない間はこの基準時刻からの経過をOS側が自動計算する
        // （実際の開始時刻 + それまでの合計一時停止時間）
        var effectiveStartDate: Date
        // 一時停止した瞬間の経過秒数（一時停止中の表示に使う固定値）
        var pausedElapsedSeconds: Double
        var isPaused: Bool
    }

    var recordingId: String
}
