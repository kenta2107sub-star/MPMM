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

    // FR-23
    static func minutesOnly(cost: String) -> Self {
        .init(
            title: "クラウド（Gemini）", time: "1〜2分", cost: cost,
            notes: [
                .init(symbol: "arrow.up.circle", text: "録音の音声データがGoogleのサーバーに送信されます"),
                .init(symbol: "text.badge.minus", text: "文字起こしの文章は残りません。必要になったら、後から文字起こしできます"),
                .init(symbol: "exclamationmark.triangle", text: "処理中にアプリを上へ払って終了すると、失敗することがあります")
            ],
            button: "議事録を作る"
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
    /// FR-23：文字起こしの文章がすでにあれば、そこから要約するほうが安いため出さない。
    var offersMinutesOnly = true
    /// nilなら、前回の選択から始めて、選んだものを次回のために覚える。
    var initialMinutesOnly: Bool? = nil
    /// 要約の形式は、自動要約がオフで選ばなかったときはnil。
    let onSelect: (TranscriptionMethod, SummaryFormat?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showCloudConfirm = false
    @State private var chosenFormat: SummaryFormat?
    @State private var chosenMinutesOnly: Bool?

    private static let lastMinutesOnlyKey = "lastMinutesOnly"
    private var minutesOnly: Bool {
        offersMinutesOnly && (chosenMinutesOnly ?? initialMinutesOnly ?? UserDefaults.standard.bool(forKey: Self.lastMinutesOnlyKey))
    }
    @MainActor private var showsFormat: Bool { minutesOnly || AutoSummarizeService.isEnabled }

    private var onDeviceEstimateText: String {
        if let seconds = TranscriptionEstimator.estimateOnDeviceSeconds(forDurationSeconds: durationSeconds) {
            let minutes = max(1, Int((seconds / 60).rounded()))
            return "約\(minutes)分"
        }
        return "未計測"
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
                if offersMinutesOnly {
                    header("作るもの", showsDismiss: name == nil)
                    ChoiceRow(
                        choices: [(false, AutoSummarizeService.isEnabled ? "文字起こしと議事録" : "文字起こし"), (true, "議事録だけ")],
                        selection: Binding { minutesOnly } set: { chosenMinutesOnly = $0 }
                    )
                }
                if showsFormat {
                    header("要約の形式", showsDismiss: name == nil && !offersMinutesOnly)
                    SummaryFormatPicker(selection: format)
                }
                header(minutesOnly ? "議事録の作り方" : "文字起こしの方法", showsDismiss: name == nil && !offersMinutesOnly && !showsFormat)

                if minutesOnly {
                    methodCard(.minutesOnly(cost: TranscriptionEstimator.minutesCostText(forDurationSeconds: durationSeconds)), isPrimary: true) {
                        if isFirstCloudUse { showCloudConfirm = true } else { select(.minutesOnly) }
                    }
                } else {
                    methodCard(.onDevice(time: onDeviceEstimateText, autoSummarize: AutoSummarizeService.isEnabled), isPrimary: true) {
                        select(.onDevice)
                    }
                    methodCard(.cloud(cost: TranscriptionEstimator.cloudCostText(forDurationSeconds: durationSeconds), autoSummarize: AutoSummarizeService.isEnabled), isPrimary: false) {
                        if isFirstCloudUse { showCloudConfirm = true } else { select(.cloud) }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(MPMMTheme.surface.ignoresSafeArea())
        .presentationDetents(name == nil && !offersMinutesOnly && !showsFormat ? [.fraction(0.74), .large] : [.large])
        .presentationDragIndicator(.visible)
        .alert("音声データをGoogleに送信します", isPresented: $showCloudConfirm) {
            Button("同意して実行") { select(minutesOnly ? .minutesOnly : .cloud) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text((minutesOnly ? "" : "クラウド文字起こしでは、") + "録音の音声ファイルがGemini APIに送信されます。この確認は初回のみ表示されます。")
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
        if method != .onDevice {
            UserDefaults.standard.set(true, forKey: "hasUsedCloudTranscription")
        }
        if offersMinutesOnly, initialMinutesOnly == nil {
            UserDefaults.standard.set(minutesOnly, forKey: Self.lastMinutesOnlyKey)
        }
        onSelect(method, showsFormat ? format.wrappedValue : nil)
        dismiss()
    }
}
