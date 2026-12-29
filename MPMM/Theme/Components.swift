import SwiftUI

// MARK: - 共通のボタン
//
// 主ボタン（アンバーの塗り）は1画面に1つまで。文字は黒で、アンバーとの比は9.18:1。

struct MPMMFilledButtonStyle: ButtonStyle {
    var isPrimary = true
    var height: CGFloat = 50
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(isPrimary ? MPMMTheme.background : MPMMTheme.textPrimary)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(isPrimary ? MPMMTheme.accent : MPMMTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == MPMMFilledButtonStyle {
    static var mpmmPrimary: MPMMFilledButtonStyle { .init() }
}

// MARK: - 空・処理中・エラーの共通の型

struct StatePanel<Actions: View>: View {
    let symbol: String
    var symbolColor: Color = MPMMTheme.textSecondary
    let title: String
    let message: String
    var footnote: String? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: 30))
                .foregroundStyle(symbolColor)
                .padding(.bottom, 14)
            Text(title)
                .font(.headline)
                .foregroundStyle(MPMMTheme.textPrimary)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MPMMTheme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding(.top, 8)
            if let footnote {
                Text(footnote)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(MPMMTheme.textSecondary)
                    .padding(.top, 10)
            }
            actions.padding(.top, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }
}

// MARK: - いまどの段階か（録音 → 文字起こし → 要約）

struct ProcessSteps: View {
    let status: RecordingStatus
    /// 続けて要約する設定でなければ、「要約」を出さない。待っても始まらないため。
    var includesSummary = true
    /// 議事録だけ（FR-23）なら、「文字起こし」を出さない。
    var includesTranscript = true

    private var names: [String] { ["録音"] + (includesTranscript ? ["文字起こし"] : []) + (includesSummary ? ["要約"] : []) }
    private var current: Int { status == .summarizing ? names.count - 1 : 1 }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                if index > 0 {
                    Rectangle()
                        .fill(index <= current ? MPMMTheme.accent : MPMMTheme.border)
                        .frame(height: 2)
                        .frame(maxWidth: 36)
                        .padding(.bottom, 24)
                }
                VStack(spacing: 8) {
                    ZStack {
                        if index < current {
                            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(MPMMTheme.accent)
                        } else if index == current {
                            ProgressView().tint(MPMMTheme.accent)
                        } else {
                            Image(systemName: "circle").font(.title2).foregroundStyle(MPMMTheme.textTertiary)
                        }
                    }
                    .frame(height: 28)
                    Text(name)
                        .font(.footnote.weight(index == current ? .semibold : .regular))
                        .foregroundStyle(index == current ? MPMMTheme.textPrimary : MPMMTheme.textSecondary)
                        .fixedSize()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 進み具合（FR-22）

struct ProgressMeter: View {
    let reading: ProgressReading

    var body: some View {
        VStack(spacing: 10) {
            Text(reading.percentText)
                .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(MPMMTheme.textPrimary)
            ProgressView(value: Double(reading.percent), total: 100)
                .tint(MPMMTheme.accent)
                .frame(maxWidth: 280)
                .accessibilityHidden(true)
            Text(reading.remainingText)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(MPMMTheme.textPrimary)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 横に並べた選択肢

struct ChoiceRow<Value: Hashable>: View {
    let choices: [(value: Value, name: String)]
    @Binding var selection: Value
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            ForEach(choices, id: \.value) { choice in
                let isSelected = choice.value == selection
                Button { selection = choice.value } label: {
                    Text(choice.name)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? MPMMTheme.textPrimary : MPMMTheme.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(MPMMTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium))
                        .overlay {
                            RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium)
                                .strokeBorder(isSelected ? MPMMTheme.accent : MPMMTheme.border, lineWidth: isSelected ? 2 : 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

// MARK: - 要約の形式の選択（FR-05）

struct SummaryFormatPicker: View {
    @Binding var selection: SummaryFormat

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChoiceRow(choices: SummaryFormat.allCases.map { ($0, $0.name) }, selection: $selection)
            Text(selection.explanation)
                .font(.footnote)
                .foregroundStyle(MPMMTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
