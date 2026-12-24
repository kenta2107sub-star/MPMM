import SwiftUI

// MARK: - 文字起こし方式選択シート（FR-16）
//
// 録音停止直後（SCR-03）とSCR-02の「文字起こしを開始」「再試行」の両方から呼ばれる共通コンポーネント。
// 方式の決定と実行開始はしない（onSelectで呼び出し元に委譲する）。

struct TranscriptionMethodSheetView: View {
    let durationSeconds: Double
    let dismissLabel: String
    let onSelect: (TranscriptionMethod) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showCloudConfirm = false

    private var onDeviceEstimateText: String {
        if let seconds = TranscriptionEstimator.estimateOnDeviceSeconds(forDurationSeconds: durationSeconds) {
            let minutes = max(1, Int((seconds / 60).rounded()))
            return "約\(minutes)分"
        }
        return "初回のため未計測"
    }

    private var cloudCostText: String {
        let yen = TranscriptionEstimator.estimateCloudCostJPY(forDurationSeconds: durationSeconds)
        let rounded = max(1, Int(yen.rounded(.up)))
        return "約\(rounded)円（概算）"
    }

    private var isFirstCloudUse: Bool {
        !UserDefaults.standard.bool(forKey: "hasUsedCloudTranscription")
    }

    // 自動要約がオンなら、オンデバイスでも続く要約（FR-05）で文章がGeminiへ送られ、料金がかかる。
    static func onDeviceCard(autoSummarize: Bool) -> (title: String, cost: String, notes: [String]) {
        guard autoSummarize else { return ("オンデバイス（無料）", "費用：0円", []) }
        return (
            "オンデバイス",
            "費用：文字起こし0円＋要約の料金",
            ["自動要約がオンのため、文字起こしの文章がGoogleのサーバーに送信されます"]
        )
    }

    static func cloudCost(_ estimate: String, autoSummarize: Bool) -> String {
        "費用：\(estimate)" + (autoSummarize ? "＋要約の料金" : "")
    }

    var body: some View {
        let autoSummarize = AutoSummarizeService.isEnabled
        let onDevice = Self.onDeviceCard(autoSummarize: autoSummarize)
        ScrollView {
            VStack(spacing: 16) {
                Text("文字起こし方式を選択")
                    .font(.mpmmDisplay(18, weight: .semibold))
                    .foregroundStyle(MPMMTheme.textPrimary)
                    .padding(.top, 24)

                methodCard(
                    title: onDevice.title,
                    estimateLabel: "推定時間：\(onDeviceEstimateText)",
                    costLabel: onDevice.cost,
                    notes: onDevice.notes,
                    buttonLabel: "オンデバイスで実行"
                ) {
                    select(.onDevice)
                }

                methodCard(
                    title: "クラウド（Gemini API）",
                    estimateLabel: "推定時間：1〜2分程度（回線速度により変動）",
                    costLabel: Self.cloudCost(cloudCostText, autoSummarize: autoSummarize),
                    notes: [
                        "録音の音声データがGoogleのサーバーに送信されます",
                        "実行中にアプリをApp Switcherで完全終了すると失敗する場合があります"
                    ],
                    buttonLabel: "クラウドで実行（Gemini）"
                ) {
                    if isFirstCloudUse {
                        showCloudConfirm = true
                    } else {
                        select(.cloud)
                    }
                }

                Button(dismissLabel) {
                    dismiss()
                }
                .foregroundStyle(MPMMTheme.textSecondary)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .padding(.horizontal, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity)
        .background(MPMMTheme.background.ignoresSafeArea())
        // .mediumでは「あとで」が隠れるため、すべてのボタンが見える高さで開く。
        .presentationDetents([.fraction(0.7), .large])
        .alert("音声データをGoogleに送信します", isPresented: $showCloudConfirm) {
            Button("同意して実行") { select(.cloud) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("クラウド文字起こしでは、録音の音声ファイルがGemini APIに送信されます。この確認は初回のみ表示されます。")
        }
    }

    private func methodCard(
        title: String,
        estimateLabel: String,
        costLabel: String,
        notes: [String],
        buttonLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(MPMMTheme.textPrimary)
            Text(estimateLabel)
                .font(.subheadline)
                .foregroundStyle(MPMMTheme.textSecondary)
            Text(costLabel)
                .font(.subheadline)
                .foregroundStyle(MPMMTheme.textSecondary)
            ForEach(notes, id: \.self) { note in
                Text("⚠️ \(note)")
                    .font(.caption)
                    .foregroundStyle(MPMMTheme.accent)
            }
            Button(buttonLabel, action: action)
                .buttonStyle(.borderedProminent)
                .tint(MPMMTheme.accent)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
        .padding(16)
        .background(MPMMTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium))
    }

    private func select(_ method: TranscriptionMethod) {
        if method == .cloud {
            UserDefaults.standard.set(true, forKey: "hasUsedCloudTranscription")
        }
        onSelect(method)
        dismiss()
    }
}
