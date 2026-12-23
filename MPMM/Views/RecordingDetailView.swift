import SwiftUI
import CoreData
import MarkdownUI

struct RecordingDetailView: View {
    @ObservedObject var recording: Recording
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext

    @StateObject private var viewModel = RecordingDetailViewModel()

    // Core Data の文字起こし・要約（recordingId で絞り込み）
    @FetchRequest private var transcriptions: FetchedResults<Transcription>
    @FetchRequest private var summaries: FetchedResults<Summary>

    // UI ローカル状態
    @State private var selectedTab = 0
    @State private var isEditingTranscription = false
    @State private var editBuffer = ""
    @State private var copyFeedback: CopyTarget? = nil
    @State private var showDeleteAlert = false
    @State private var showRenameAlert = false
    @State private var renameBuffer = ""
    @State private var isSeeking = false
    @State private var seekPosition: Double = 0
    @State private var needsAPIKey = false
    @State private var showSettings = false

    init(recording: Recording, onDelete: @escaping () -> Void) {
        _recording = ObservedObject(wrappedValue: recording)
        self.onDelete = onDelete
        let id = recording.id
        _transcriptions = FetchRequest(
            sortDescriptors: [],
            predicate: id != nil
                ? NSPredicate(format: "recordingId == %@", id! as CVarArg)
                : NSPredicate(value: false)
        )
        _summaries = FetchRequest(
            sortDescriptors: [],
            predicate: id != nil
                ? NSPredicate(format: "recordingId == %@", id! as CVarArg)
                : NSPredicate(value: false)
        )
    }

    private var transcription: Transcription? { transcriptions.first }
    private var summary: Summary? { summaries.first }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                playbackControls
                    .padding()
                    .background(MPMMTheme.surface)

                Divider().overlay(MPMMTheme.border)

                tabPicker
                    .padding(.horizontal)
                    .padding(.top, 12)

                tabContent
                    .padding()
            }
        }
        .background(MPMMTheme.background.ignoresSafeArea())
        .navigationTitle(recording.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .alert("タイトルを変更", isPresented: $showRenameAlert) {
            TextField("タイトル", text: $renameBuffer)
            Button("保存") {
                let trimmed = renameBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    recording.title = trimmed
                    try? viewContext.save()
                }
            }
            Button("キャンセル", role: .cancel) {}
        }
        .alert("録音を削除しますか？", isPresented: $showDeleteAlert) {
            Button("削除", role: .destructive) {
                viewModel.stopPlayback()
                onDelete()
                dismiss()
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("この操作は元に戻せません。")
        }
        .onAppear {
            if let filePath = recording.audioFilePath {
                viewModel.loadAudio(filePath: filePath)
            }
        }
        .onDisappear {
            viewModel.stopPlayback()
        }
        .onChange(of: viewModel.playbackPosition) { _, pos in
            if !isSeeking {
                seekPosition = pos
            }
        }
        // FR-05 エラー①・FR-17 エラー③：APIキー未設定
        .alert("Gemini APIキーが未設定です", isPresented: $viewModel.showAPIKeyAlert) {
            Button("設定を開く") { showSettings = true }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("設定画面でAPIキーを入力してください。")
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        // 方式選択シートが閉じ終わる前はアラートを表示できないため、onDismissまで待つ。
        .sheet(isPresented: $viewModel.showMethodSheet, onDismiss: {
            if needsAPIKey {
                needsAPIKey = false
                viewModel.showAPIKeyAlert = true
            }
        }) {
            TranscriptionMethodSheetView(
                durationSeconds: recording.duration,
                dismissLabel: "キャンセル"
            ) { method in
                if method == .cloud, !CloudTranscriptionService.hasAPIKey {
                    needsAPIKey = true
                } else if let id = recording.id {
                    Task { await viewModel.startTranscription(method: method, recordingId: id, context: viewContext) }
                }
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isEditingTranscription {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("キャンセル") {
                    isEditingTranscription = false
                }
                .foregroundStyle(MPMMTheme.textSecondary)
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("保存") {
                    saveTranscription()
                }
                .disabled(editBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .fontWeight(.semibold)
                .foregroundStyle(MPMMTheme.accent)
                Button(role: .destructive) {
                    showDeleteAlert = true
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(MPMMTheme.danger)
                }
            }
        } else {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    renameBuffer = recording.title ?? ""
                    showRenameAlert = true
                } label: {
                    Image(systemName: "pencil")
                        .foregroundStyle(MPMMTheme.textSecondary)
                }
                Button(role: .destructive) {
                    showDeleteAlert = true
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(MPMMTheme.danger)
                }
            }
        }
    }

    // MARK: - 再生コントロール

    private var playbackControls: some View {
        VStack(spacing: 12) {
            Slider(value: $seekPosition, in: 0...1) { editing in
                isSeeking = editing
                if !editing {
                    viewModel.seek(to: seekPosition)
                }
            }
            .tint(MPMMTheme.accent)
            .disabled(viewModel.playerLoadError)

            HStack {
                Text(viewModel.formattedCurrentTime)
                    .font(.mpmmMono(12))
                    .foregroundStyle(MPMMTheme.textSecondary)
                Spacer()
                Text(viewModel.formattedDuration)
                    .font(.mpmmMono(12))
                    .foregroundStyle(MPMMTheme.textSecondary)
            }

            HStack(spacing: 32) {
                Button {
                    viewModel.stopPlayback()
                    seekPosition = 0
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.title2)
                        .foregroundStyle(MPMMTheme.textSecondary)
                }
                .buttonStyle(.mpmmPress)

                Button {
                    viewModel.togglePlayback()
                } label: {
                    Image(systemName: viewModel.isPlaying
                          ? "pause.circle.fill"
                          : "play.circle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(viewModel.playerLoadError ? MPMMTheme.textTertiary : MPMMTheme.accent)
                }
                .buttonStyle(.mpmmPress)
                .disabled(viewModel.playerLoadError)
            }

            if viewModel.playerLoadError {
                Text("音声ファイルを読み込めませんでした。")
                    .font(.caption)
                    .foregroundStyle(MPMMTheme.danger)
            }
        }
    }

    // MARK: - タブ

    private var tabPicker: some View {
        HStack(spacing: 0) {
            tabButton(title: "文字起こし", tag: 0)
            tabButton(title: "要約", tag: 1)
        }
    }

    private func tabButton(title: String, tag: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { selectedTab = tag }
        } label: {
            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 14, weight: selectedTab == tag ? .semibold : .regular))
                    .foregroundStyle(selectedTab == tag ? MPMMTheme.textPrimary : MPMMTheme.textTertiary)
                Rectangle()
                    .fill(selectedTab == tag ? MPMMTheme.accent : Color.clear)
                    .frame(height: 2)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var tabContent: some View {
        if selectedTab == 0 {
            transcriptionTabContent
        } else {
            summaryTabContent
        }
    }

    // MARK: - 文字起こしタブ

    @ViewBuilder
    private var transcriptionTabContent: some View {
        if viewModel.isTranscribing || recording.statusEnum == .transcribing {
            processingView(label: "文字起こし中...")
        } else if let error = viewModel.transcriptionError {
            errorBanner(message: error.message, retryAction: error.canRetry ? {
                viewModel.presentMethodSheet()
            } : nil)
        } else if recording.statusEnum == .error, transcription?.text?.isEmpty != false {
            // FR-17のクラウド文字起こし失敗（background URLSessionのデリゲート内で発生）や、
            // FR-18の起動時遅延実行など、このViewModelの呼び出しを経由せずに
            // Core Data上のstatusだけが"error"になったケースを拾うフォールバック。
            // これがないと「文字起こしが未実行です」という誤った表示になってしまう（FR-17 表示（異常系）参照）。
            // FR-15 エラー①：音声を読めない録音（0秒）は、再試行しても成功しない。
            errorBanner(message: recording.lastErrorDetail ?? "文字起こしに失敗しました。もう一度試してください。",
                        retryAction: recording.duration > 0 ? { viewModel.presentMethodSheet() } : nil)
        } else if let text = transcription?.text, !text.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if transcription?.isEdited == true {
                    HStack {
                        Text("編集済み")
                            .font(.caption2)
                            .fontWeight(.medium)
                            .foregroundStyle(MPMMTheme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .overlay(Capsule().stroke(MPMMTheme.border, lineWidth: 1))
                        Spacer()
                    }
                }
                if isEditingTranscription {
                    TextEditor(text: $editBuffer)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 200)
                        .font(.body)
                        .foregroundStyle(MPMMTheme.textPrimary)
                        .padding(8)
                        .background(MPMMTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium))
                } else {
                    Text(text)
                        .font(.body)
                        .foregroundStyle(MPMMTheme.textPrimary)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(MPMMTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium))
                }
                actionBar(text: text, tab: .transcription)
            }
        } else {
            emptyTabView(
                message: "文字起こしが未実行です。",
                buttonLabel: "文字起こしを開始"
            ) {
                viewModel.presentMethodSheet()
            }
        }
    }

    // MARK: - 要約タブ（FR-05 / MarkdownUI）

    @ViewBuilder
    private var summaryTabContent: some View {
        if viewModel.isSummarizing || recording.statusEnum == .summarizing {
            processingView(label: "要約中...")
        } else if let error = viewModel.summaryError {
            errorBanner(message: error.message, retryAction: error.canRetry ? {
                if let id = recording.id {
                    Task { await viewModel.startSummarization(recordingId: id, context: viewContext) }
                }
            } : nil)
        } else if recording.statusEnum == .error, let transcribedText = transcription?.text, !transcribedText.isEmpty,
                  summary?.text?.isEmpty != false {
            // FR-17完了直後の連鎖実行やFR-18（起動時遅延実行）はこのViewModelを経由せずに
            // SummarizationServiceを呼ぶため、失敗してもviewModel.summaryErrorには反映されない。
            // 文字起こしテキストは存在するのにstatusが"error"の場合は要約側の失敗と判断してバナーを出す
            // （FR-05 表示（異常系）参照）。
            errorBanner(message: recording.lastErrorDetail ?? "要約に失敗しました。もう一度試してください。") {
                if let id = recording.id {
                    Task { await viewModel.startSummarization(recordingId: id, context: viewContext) }
                }
            }
        } else if let text = summary?.text, !text.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Markdown(text)
                    // FR-05：保存済みの要約を開くだけで、本文に含まれる画像URLへ通信しない。
                    .markdownImageProvider(.asset)
                    .markdownInlineImageProvider(.asset)
                    .markdownTheme(.mpmm)
                    .padding(16)
                    .background(MPMMTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium))
                actionBar(text: text, tab: .summary)
            }
        } else if transcription?.text != nil {
            emptyTabView(
                message: "要約が未実行です。",
                buttonLabel: "要約を開始"
            ) {
                if let id = recording.id {
                    Task { await viewModel.startSummarization(recordingId: id, context: viewContext) }
                }
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "text.quote")
                    .font(.system(size: 36))
                    .foregroundStyle(MPMMTheme.textTertiary)
                Text("先に文字起こしを実行してください。")
                    .foregroundStyle(MPMMTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        }
    }

    // MARK: - アクションバー

    private enum CopyTarget { case transcription, summary }

    private func actionBar(text: String, tab: CopyTarget) -> some View {
        HStack(spacing: 12) {
            Button {
                UIPasteboard.general.string = text
                withAnimation { copyFeedback = tab }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    withAnimation { copyFeedback = nil }
                }
            } label: {
                Label(
                    copyFeedback == tab ? "コピーしました ✓" : "コピー",
                    systemImage: copyFeedback == tab ? "checkmark" : "doc.on.doc"
                )
                .font(.subheadline)
            }
            .buttonStyle(.bordered)
            .tint(MPMMTheme.accent)

            ShareLink(item: text) {
                Label("共有", systemImage: "square.and.arrow.up")
                    .font(.subheadline)
            }
            .buttonStyle(.bordered)
            .tint(MPMMTheme.accent)

            Spacer()

            if tab == .transcription && !isEditingTranscription {
                Button {
                    editBuffer = transcription?.text ?? ""
                    isEditingTranscription = true
                } label: {
                    Label("編集", systemImage: "pencil")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .tint(MPMMTheme.accent)
            }
        }
    }

    // MARK: - サブビュー

    private func processingView(label: String) -> some View {
        VStack(spacing: 16) {
            ProgressView()
                .tint(MPMMTheme.accent)
                .scaleEffect(1.2)
            Text(label)
                .foregroundStyle(MPMMTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func emptyTabView(message: String, buttonLabel: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform")
                .font(.system(size: 36))
                .foregroundStyle(MPMMTheme.textTertiary)
            Text(message)
                .foregroundStyle(MPMMTheme.textSecondary)
            Button(buttonLabel, action: action)
                .buttonStyle(.borderedProminent)
                .tint(MPMMTheme.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    @ViewBuilder
    private func errorBanner(message: String, retryAction: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(MPMMTheme.danger)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(MPMMTheme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
            .background(MPMMTheme.danger.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: MPMMTheme.radiusSmall))

            if let retryAction {
                Button("再試行", action: retryAction)
                    .buttonStyle(.bordered)
                    .tint(MPMMTheme.danger)
            }
        }
    }

    // MARK: - 文字起こし保存（FR-08）

    private func saveTranscription() {
        guard let t = transcriptions.first else { return }
        t.text = editBuffer
        t.isEdited = true
        try? viewContext.save()
        isEditingTranscription = false
    }
}
