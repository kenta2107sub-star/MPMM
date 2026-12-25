import SwiftUI

// MARK: - 文字起こし方式選択シート（FR-16）
//
// 録音停止直後（SCR-03）とSCR-02の「文字起こしを始める」「もう一度試す」の両方から呼ばれる共通コンポーネント。
// 方式の決定と実行開始はしない（onSelectで呼び出し元に委譲する）。

// 送信と料金の注意は、画面とテストで同じ文を使う。
struct TranscriptionMethodCard: Equatable {
    struct Note: Equatable {
        let symbol: String, text: String
    }

    let title: String, time: String, cost: String, notes: [Note], button: String

    // 自動要約がオンなら、オンデバイスでも続く要約（FR-05）で文章がGeminiへ送られ、料金がかかる。
    static func onDevice(time: String, autoSummarize: Bool) -> Self {
        let summary = Note(symbol: "arrow.up.circle", text: "自動要約がオンのため、文字起こしの文章はGoogleのサーバーに送信され、料金がかかります")
        return .init(
            title: "オンデバイス", time: time, cost: "0円" + (autoSummarize ? "＋要約" : ""),
            notes: [.init(symbol: "iphone", text: "音声はiPhoneの外に出ません。終わるまでアプリを開いたままにしてください")] + (autoSummarize ? [summary] : []),
            button: "オンデバイスで実行"
        )
    }

    static func cloud(cost: String, autoSummarize: Bool) -> Self {
        .init(
            title: "クラウド（Gemini）", time: "1〜2分", cost: cost + (autoSummarize ? "＋要約" : ""),
            notes: [
                .init(symbol: "arrow.up.circle", text: autoSummarize
                    ? "録音の音声データと、要約のための文章がGoogleのサーバーに送信されます"
                    : "録音の音声データがGoogleのサーバーに送信されます"),
                .init(symbol: "exclamationmark.triangle", text: "処理中にアプリを上へ払って終了すると、失敗することがあります")
            ],
            button: "クラウドで実行"
        )
    }
}

struct TranscriptionMethodSheetView: View {
    let durationSeconds: Double
    let dismissLabel: String
    /// FR-14：録音を止めた直後だけ、名前を付けられるようにする。
    var name: Binding<String>? = nil
    var recentNames: [String] = []
    /// FR-05：最初に選ばれている、要約の形式。
    var initialFormat = SummaryFormatStore().format(for: nil)
    /// 要約の形式は、自動要約がオフで選ばなかったときはnil。
    let onSelect: (TranscriptionMethod, SummaryFormat?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showCloudConfirm = false
    @State private var chosenFormat: SummaryFormat?

    private var onDeviceEstimateText: String {
        if let seconds = TranscriptionEstimator.estimateOnDeviceSeconds(forDurationSeconds: durationSeconds) {
            let minutes = max(1, Int((seconds / 60).rounded()))
            return "約\(minutes)分"
        }
        return "未計測"
    }

    private var cloudCostText: String {
        let yen = TranscriptionEstimator.estimateCloudCostJPY(forDurationSeconds: durationSeconds)
        let rounded = max(1, Int(yen.rounded(.up)))
        return "約\(rounded)円"
    }

    private var isFirstCloudUse: Bool {
        !UserDefaults.standard.bool(forKey: "hasUsedCloudTranscription")
    }

    var body: some View {
        ScrollView {
            // 録音直後に名前と形式の欄が加わっても、両方の実行ボタンが1画面に収まる間隔にする。
            VStack(alignment: .leading, spacing: 12) {
                if let name {
                    header("録音の名前", showsDismiss: true)
                    nameField(name)
                }
                if AutoSummarizeService.isEnabled {
                    header("要約の形式", showsDismiss: name == nil)
                    SummaryFormatPicker(selection: format)
                }
                header("文字起こしの方法", showsDismiss: name == nil && !AutoSummarizeService.isEnabled)

                methodCard(.onDevice(time: onDeviceEstimateText, autoSummarize: AutoSummarizeService.isEnabled), isPrimary: true) {
                    select(.onDevice)
                }
                methodCard(.cloud(cost: cloudCostText, autoSummarize: AutoSummarizeService.isEnabled), isPrimary: false) {
                    if isFirstCloudUse { showCloudConfirm = true } else { select(.cloud) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(MPMMTheme.surface.ignoresSafeArea())
        .presentationDetents(name == nil && !AutoSummarizeService.isEnabled ? [.fraction(0.74), .large] : [.large])
        .presentationDragIndicator(.visible)
        .alert("音声データをGoogleに送信します", isPresented: $showCloudConfirm) {
            Button("同意して実行") { select(.cloud) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("クラウド文字起こしでは、録音の音声ファイルがGemini APIに送信されます。この確認は初回のみ表示されます。")
        }
    }

    private var format: Binding<SummaryFormat> {
        Binding { chosenFormat ?? initialFormat } set: { chosenFormat = $0 }
    }

    private func nameField(_ name: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("", text: name, prompt: Text("あとで付けることもできます").foregroundStyle(MPMMTheme.textSecondary))
                .font(.body)
                .foregroundStyle(MPMMTheme.textPrimary)
                .submitLabel(.done)
                .padding(.horizontal, 14)
                .frame(minHeight: 50)
                .background(MPMMTheme.background, in: RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium))
                .overlay(RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium).stroke(MPMMTheme.border, lineWidth: 1))
            if !recentNames.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(recentNames, id: \.self) { recent in
                            Button { name.wrappedValue = recent } label: {
                                Text(recent)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .foregroundStyle(MPMMTheme.textPrimary)
                                    .frame(maxWidth: 210)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .background(MPMMTheme.surfaceElevated, in: Capsule())
                            }
                        }
                    }
                }
            }
        }
    }

    private func header(_ title: String, showsDismiss: Bool) -> some View {
        HStack {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(MPMMTheme.textPrimary)
            Spacer()
            if showsDismiss {
                Button { dismiss() } label: {
                    Text(dismissLabel).font(.body).foregroundStyle(MPMMTheme.accent)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
                }
            }
        }
        .frame(minHeight: showsDismiss ? 44 : nil)
        .padding(.top, showsDismiss ? 0 : 6)
    }

    // 送信と料金の注意は、押すボタンのすぐ上に出す。
    private func methodCard(_ card: TranscriptionMethodCard, isPrimary: Bool, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(card.title).font(.headline).foregroundStyle(MPMMTheme.textPrimary)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 0))
            layout {
                metric("時間の目安", card.time)
                metric("費用", card.cost)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(card.notes, id: \.text) { note($0.symbol, $0.text) }
            }
            Button(card.button, action: action)
                .buttonStyle(MPMMFilledButtonStyle(isPrimary: isPrimary, height: 46))
                .padding(.top, 2)
        }
        .padding(14)
        .background(MPMMTheme.background, in: RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.caption).foregroundStyle(MPMMTheme.textSecondary)
            Text(value).font(.system(.title3, design: .monospaced).weight(.medium)).foregroundStyle(MPMMTheme.textPrimary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.footnote).foregroundStyle(MPMMTheme.accent).frame(width: 18)
            Text(text).font(.footnote).foregroundStyle(MPMMTheme.textSecondary).lineSpacing(2)
        }
    }

    @MainActor
    private func select(_ method: TranscriptionMethod) {
        if method == .cloud {
            UserDefaults.standard.set(true, forKey: "hasUsedCloudTranscription")
        }
        onSelect(method, AutoSummarizeService.isEnabled ? format.wrappedValue : nil)
        dismiss()
    }
}
