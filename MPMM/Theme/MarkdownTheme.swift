import SwiftUI
import MarkdownUI

// MARK: - 要約タブ用 Markdown テーマ
//
// 見出しはserif、本文はsans、コードはmonoという MPMMTheme の階層をそのまま反映する。

extension Theme {
    static let mpmm = Theme()
        .text {
            ForegroundColor(MPMMTheme.textPrimary)
            FontSize(15)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.85))
            ForegroundColor(MPMMTheme.accent)
            BackgroundColor(MPMMTheme.surfaceElevated)
        }
        .strong {
            FontWeight(.semibold)
        }
        .link {
            ForegroundColor(MPMMTheme.accent)
        }
        .heading1 { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.15))
                .markdownMargin(top: 8, bottom: 12)
                .markdownTextStyle {
                    FontFamily(.system(.serif))
                    FontWeight(.bold)
                    FontSize(.em(1.6))
                    ForegroundColor(MPMMTheme.textPrimary)
                }
        }
        .heading2 { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.15))
                .markdownMargin(top: 20, bottom: 10)
                .markdownTextStyle {
                    FontFamily(.system(.serif))
                    FontWeight(.semibold)
                    FontSize(.em(1.3))
                    ForegroundColor(MPMMTheme.textPrimary)
                }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: 16, bottom: 8)
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.05))
                    ForegroundColor(MPMMTheme.accent)
                }
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.3))
                .markdownMargin(top: 0, bottom: 12)
        }
        .listItem { configuration in
            configuration.label
                .markdownMargin(top: .em(0.3))
        }
        .blockquote { configuration in
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(MPMMTheme.accent.opacity(0.6))
                    .relativeFrame(width: .em(0.2))
                configuration.label
                    .markdownTextStyle { ForegroundColor(MPMMTheme.textSecondary) }
                    .relativePadding(.horizontal, length: .em(1))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .table { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .markdownTableBorderStyle(.init(color: MPMMTheme.border))
                .markdownTableBackgroundStyle(
                    .alternatingRows(MPMMTheme.surface, MPMMTheme.surfaceElevated)
                )
                .markdownMargin(top: 0, bottom: 12)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 {
                        FontWeight(.semibold)
                        ForegroundColor(MPMMTheme.accent)
                    }
                    BackgroundColor(nil)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
                .relativeLineSpacing(.em(0.25))
        }
        .thematicBreak {
            Divider()
                .overlay(MPMMTheme.border)
                .markdownMargin(top: 16, bottom: 16)
        }
}
