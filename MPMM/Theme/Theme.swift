import SwiftUI
import UIKit

// MARK: - MPMM デザインシステム
//
// 「録音・文字起こし・要約という道具としての信頼性」を軸にしたミニマル・プロ方向。
// 黒基調 + アンバー（テープレコーダーのインジケーターランプを想起させる単色アクセント）で
// 情報階層をタイポグラフィで作る。ライト/ダーク切替はせず、ブランドとして黒基調に固定する。

enum MPMMTheme {

    // MARK: - Color

    /// アプリの背景（最も暗い階層）
    static let background = Color(hex: 0x0A0A0B)
    /// カード・行の背景（背景より一段明るい）
    static let surface = Color(hex: 0x16161A)
    /// シート・モーダル・入力欄の背景（さらに一段明るい）
    static let surfaceElevated = Color(hex: 0x1E1E22)
    /// 区切り線・枠線
    static let border = Color(hex: 0x2A2A2F)

    /// 本文・見出し（暖色寄りのオフホワイト）
    static let textPrimary = Color(hex: 0xF5F3EE)
    /// 補足情報
    static let textSecondary = Color(hex: 0x9C9B97)
    /// プレースホルダー・非活性
    static let textTertiary = Color(hex: 0x605F5B)

    /// メインアクセント：録音機材のインジケーターランプを想起させるアンバー
    static let accent = Color(hex: 0xE8A33D)
    /// 録音中・削除・エラーの強い警告色
    static let danger = Color(hex: 0xFF4433)
    /// 完了状態（文字起こし済み）
    static let success = Color(hex: 0x63B37A)
    /// 完了状態（要約済み。transcribedと区別するための色）
    static let summarizedColor = Color(hex: 0x9D7FE8)
    /// エラー状態（recordingの赤と区別するための色）
    static let errorColor = Color(hex: 0xFF6B35)
    /// 未処理・待機状態
    static let idle = Color(hex: 0x6B6A66)

    // MARK: - Corner Radius

    static let radiusSmall: CGFloat = 8
    static let radiusMedium: CGFloat = 14
    static let radiusLarge: CGFloat = 22
}

// MARK: - Typography
//
// 見出し：New York（serif）で編集ツールらしい信頼感を演出
// 数値・時刻：monospaced で計器的な精度を演出
// 本文：システムフォント（サンセリフ）

extension Font {
    static func mpmmDisplay(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    static func mpmmMono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Color(hex:)

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - 押下時のスプリング演出（録音ボタン・操作ボタン共通）

struct MPMMPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == MPMMPressStyle {
    static var mpmmPress: MPMMPressStyle { MPMMPressStyle() }
}

// MARK: - UIKit 側の外観（NavigationBar・List背景）を一括設定

extension MPMMTheme {
    static func applyGlobalAppearance() {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(background)
        appearance.shadowColor = UIColor(border)

        if let largeDescriptor = UIFontDescriptor
            .preferredFontDescriptor(withTextStyle: .largeTitle)
            .withDesign(.serif)?
            .withSymbolicTraits(.traitBold) {
            appearance.largeTitleTextAttributes = [
                .foregroundColor: UIColor(textPrimary),
                .font: UIFont(descriptor: largeDescriptor, size: 0)
            ]
        } else {
            appearance.largeTitleTextAttributes = [.foregroundColor: UIColor(textPrimary)]
        }

        if let titleDescriptor = UIFontDescriptor
            .preferredFontDescriptor(withTextStyle: .headline)
            .withDesign(.serif) {
            appearance.titleTextAttributes = [
                .foregroundColor: UIColor(textPrimary),
                .font: UIFont(descriptor: titleDescriptor, size: 0)
            ]
        } else {
            appearance.titleTextAttributes = [.foregroundColor: UIColor(textPrimary)]
        }

        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
        UINavigationBar.appearance().tintColor = UIColor(accent)

        UITableView.appearance().backgroundColor = UIColor(background)

        let toolbarAppearance = UIToolbarAppearance()
        toolbarAppearance.configureWithOpaqueBackground()
        toolbarAppearance.backgroundColor = UIColor(surfaceElevated)
        UIToolbar.appearance().standardAppearance = toolbarAppearance
        UIToolbar.appearance().scrollEdgeAppearance = toolbarAppearance
    }
}
