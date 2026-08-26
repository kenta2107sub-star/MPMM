import Foundation

struct MockRecording: Identifiable {
    let id: UUID
    let title: String
    let formattedDuration: String
    let formattedCreatedAt: String
    var status: RecordingStatus
}

struct MockTranscription {
    let id: UUID
    let recordingId: UUID
    var text: String
    var isEdited: Bool
}

struct MockSummary {
    let id: UUID
    let recordingId: UUID
    let text: String
}

enum MockData {
    static var recordings: [MockRecording] = [
        MockRecording(
            id: UUID(),
            title: "録音 2026/06/26 14:30",
            formattedDuration: "12:34",
            formattedCreatedAt: "2026/06/26 14:30",
            status: .summarized
        ),
        MockRecording(
            id: UUID(),
            title: "録音 2026/06/26 10:15",
            formattedDuration: "05:20",
            formattedCreatedAt: "2026/06/26 10:15",
            status: .transcribed
        ),
        MockRecording(
            id: UUID(),
            title: "録音 2026/06/25 16:00",
            formattedDuration: "30:30",
            formattedCreatedAt: "2026/06/25 16:00",
            status: .idle
        ),
        MockRecording(
            id: UUID(),
            title: "録音 2026/06/25 09:00",
            formattedDuration: "01:30",
            formattedCreatedAt: "2026/06/25 09:00",
            status: .error
        )
    ]

    static let transcriptionText = """
    本日はお集まりいただきありがとうございます。まず前回の議題の確認から始めます。先月の売上レポートについては田中さんから報告をお願いします。はい、先月の売上は前月比105パーセントとなりました。特にオンラインチャネルの伸びが顕著で、前月比120パーセントを記録しています。次に来月のマーケティング施策について議論したいと思います。山田さん、提案をお願いします。SNSキャンペーンを強化する方針で考えています。具体的にはインスタグラムとXを中心に展開し、インフルエンサーとのコラボも検討しています。予算については別途調整が必要ですが、おおよそ50万円程度を想定しています。
    """

    static let summaryText = """
    # 議事録

    ## 概要
    前月の売上報告と来月のマーケティング施策について議論した。売上は前月比105%と順調。来月はSNSキャンペーンを強化する方向で合意した。

    ## 議題・討議内容
    - 前月売上レポート：全体105%・オンライン120%と好調
    - 来月マーケティング施策：インスタグラム・Xを中心としたSNSキャンペーン・インフルエンサーコラボを検討

    ## 決定事項
    - SNSキャンペーン強化の方針で進める
    - 予算50万円程度を想定（別途調整）

    ## アクションアイテム
    | 担当 | 内容 | 期限 |
    |---|---|---|
    | 山田 | SNSキャンペーン詳細計画の提出 | 来週金曜 |
    | 田中 | 予算調整案の作成 | 再来週月曜 |
    """
}
