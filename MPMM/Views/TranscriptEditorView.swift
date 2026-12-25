import SwiftUI

// MARK: - 文字起こしの編集（FR-08）
//
// 詳細画面の中で編集すると、戻る操作で直した内容が消える。専用の画面に分け、変更があれば必ず確かめる。

struct TranscriptDraft {
    let original: String
    var text: String

    // 詳細画面と同じ段落で見せ、直したい場所を探しやすくする。
    init(_ text: String) {
        original = TranscriptParagraphs.split(text).joined(separator: "\n\n")
        self.text = original
    }

    var hasChanges: Bool { text != original }
    var canSave: Bool { hasChanges && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct TranscriptEditorView: View {
    @ObservedObject private var player: PlaybackViewModel
    let onSave: (String) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var draft: TranscriptDraft
    @State private var showDiscard = false
    @State private var showSaveError = false

    init(text: String, player: PlaybackViewModel, onSave: @escaping (String) -> Bool) {
        self.player = player
        self.onSave = onSave
        _draft = State(initialValue: TranscriptDraft(text))
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $draft.text)
                .font(.body)
                .lineSpacing(6)
                .foregroundStyle(MPMMTheme.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 15)
                .padding(.top, 8)
                .background(MPMMTheme.background.ignoresSafeArea())
                .safeAreaInset(edge: .bottom, spacing: 0) { playerBar }
                .navigationTitle("文字起こしを編集")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("キャンセル") { if draft.hasChanges { showDiscard = true } else { dismiss() } }
                            .foregroundStyle(MPMMTheme.textSecondary)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { if onSave(draft.text) { dismiss() } else { showSaveError = true } }
                            .fontWeight(.semibold)
                            .disabled(!draft.canSave)
                    }
                }
                .confirmationDialog("直した内容を破棄しますか？", isPresented: $showDiscard, titleVisibility: .visible) {
                    Button("破棄する", role: .destructive) { dismiss() }
                    Button("編集を続ける", role: .cancel) {}
                }
                .alert("保存できませんでした", isPresented: $showSaveError) {
                    Button("OK", role: .cancel) {}
                } message: { Text("直した内容は残っています。もう一度「保存」を押してください。") }
        }
        .interactiveDismissDisabled(draft.hasChanges)
    }

    // 聞き直しながら直せるようにする。
    private var playerBar: some View {
        HStack(spacing: 4) {
            barButton("gobackward.15", "15秒戻す") { player.skip(-15) }
            barButton(player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "一時停止" : "再生") { player.toggle() }
            barButton("goforward.15", "15秒進める") { player.skip(15) }
            Spacer()
            Text("\(player.time(at: player.position)) / \(player.totalTime)")
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(MPMMTheme.textSecondary)
        }
        .disabled(player.loadError)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(MPMMTheme.surface)
        .overlay(alignment: .top) { Rectangle().fill(MPMMTheme.border).frame(height: 1) }
    }

    private func barButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19)).foregroundStyle(MPMMTheme.accent).frame(width: 48, height: 44)
        }
        .accessibilityLabel(label)
    }
}
