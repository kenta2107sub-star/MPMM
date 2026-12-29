import SwiftUI
import CoreData
import MarkdownUI

struct RecordingDetailView: View {
    @ObservedObject var recording: Recording
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext

    @StateObject private var viewModel = RecordingDetailViewModel()
    @ObservedObject private var progress = ProcessingProgressTracker.shared

    // Core Data の文字起こし・要約（recordingId で絞り込み）
    @FetchRequest private var transcriptions: FetchedResults<Transcription>
    @FetchRequest private var summaries: FetchedResults<Summary>

    // UI ローカル状態
    @State private var selectedTab = 0
    @State private var didChooseTab = false
    @State private var isEditingTranscription = false
    @State private var isCopied = false
    @State private var showDeleteAlert = false
    @State private var showRenameAlert = false
    @State private var renameBuffer = ""
    @State private var needsAPIKey = false
    @State private var showSettings = false
    @State private var showSwitchAlert = false
    @State private var summaryFormat: SummaryFormat
    @State private var remakeFormat: SummaryFormat?

    init(recording: Recording, onDelete: @escaping () -> Void) {
        _recording = ObservedObject(wrappedValue: recording)
        self.onDelete = onDelete
        let id = recording.id
        _summaryFormat = State(initialValue: SummaryFormatStore().format(for: id))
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
        // 再生とタブは上に固定し、長い文章を読みながら操作できるようにする。
        VStack(spacing: 0) {
            PlaybackBar(player: viewModel.playback)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 6)
                .background(MPMMTheme.surface)
            tabPicker
            ScrollView {
                tabContent
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
        .background(MPMMTheme.background.ignoresSafeArea())
        .navigationTitle(recording.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .sheet(isPresented: $isEditingTranscription) {
            TranscriptEditorView(text: transcription?.text ?? "", player: viewModel.playback, onSave: saveTranscription)
        }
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
                viewModel.playback.stop()
                onDelete()
                dismiss()
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("この操作は元に戻せません。")
        }
        .onAppear {
            chooseInitialTab()
            if let filePath = recording.audioFilePath {
                viewModel.playback.load(filePath: filePath)
            }
        }
        .onDisappear {
            viewModel.playback.stop()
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
        // FR-04：途中でクラウドに切り替える
        .alert("クラウドに切り替えますか？", isPresented: $showSwitchAlert) {
            Button("切り替える") {
                guard let id = recording.id else { return }
                UserDefaults.standard.set(true, forKey: "hasUsedCloudTranscription")
                Task { await viewModel.switchToCloud(recordingId: id, context: viewContext) }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(CloudSwitchText.message(
                cost: TranscriptionEstimator.cloudCostText(forDurationSeconds: recording.duration),
                autoSummarize: AutoSummarizeService.isEnabled
            ))
        }
        // FR-05：別の形式で作り直す
        .alert("「\(remakeFormat?.name ?? "")」で作り直しますか？",
               isPresented: Binding { remakeFormat != nil } set: { if !$0 { remakeFormat = nil } }, presenting: remakeFormat) { format in
            Button("作り直す") { summarize(as: format) }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text(hasTranscript
                 ? "今の要約は置き換わります。文字起こしの文章をGoogleのサーバーに送信し、料金がかかります。"
                 : MinutesText.remakeMessage(cost: TranscriptionEstimator.minutesCostText(forDurationSeconds: recording.duration)))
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
                dismissLabel: "キャンセル",
                initialFormat: summaryFormat,
                offersMinutesOnly: !hasTranscript,
                initialMinutesOnly: viewModel.opensMinutesOnly
            ) { method, format in
                if let format, let id = recording.id {
                    SummaryFormatStore().choose(format, for: id)
                    summaryFormat = format
                }
                if method != .onDevice, !CloudTranscriptionService.hasAPIKey {
                    needsAPIKey = true
                } else if let id = recording.id {
                    if method == .minutesOnly { selectedTab = 1 }
                    Task { await viewModel.startTranscription(method: method, recordingId: id, context: viewContext) }
                }
            }
        }
    }

    // 要約があるとき、または要約で失敗したときは、要約から見せる。文字起こしのやり直しの失敗は、文字起こしから見せる。
    private func chooseInitialTab() {
        guard !didChooseTab else { return }
        didChooseTab = true
        let hasSummary = summary?.text?.isEmpty == false
        let didFail = recording.statusEnum == .error
        // 議事録だけの後（FR-23）の文字起こしの失敗は、文章がないため「エラー」になる。
        let didFailTranscript = didFail && !hasTranscript && !isMinutesOnly
        let didFailRedo = recording.statusEnum == .transcribed && recording.lastErrorDetail != nil
        if (hasSummary && !didFailRedo && !didFailTranscript) || recording.statusEnum == .summarizing || (didFail && !didFailTranscript) {
            selectedTab = 1
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(recording.displayTitle).font(.headline).foregroundStyle(MPMMTheme.textPrimary).lineLimit(1)
                Text(RecordingDates.day(recording.createdAt ?? Date()) + (recording.isUntitled ? "" : RecordingDates.time(recording.createdAt ?? Date())))
                    .font(.caption).foregroundStyle(MPMMTheme.textSecondary)
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            Menu {
                Button("名前を変更", systemImage: "character.cursor.ibeam") {
                    renameBuffer = recording.isUntitled ? "" : (recording.title ?? "")
                    showRenameAlert = true
                }
                if transcription?.text?.isEmpty == false, !isTranscribing {
                    Button("文字起こしを編集", systemImage: "pencil") { isEditingTranscription = true }
                }
                if summary?.text?.isEmpty == false, !isWorking {
                    Menu("別の形式で作り直す", systemImage: "arrow.triangle.2.circlepath") {
                        ForEach(SummaryFormat.allCases) { format in
                            Button(format.name) { remakeFormat = format }
                        }
                    }
                }
                Divider()
                Button("録音を削除", systemImage: "trash", role: .destructive) { showDeleteAlert = true }
            } label: {
                Image(systemName: "ellipsis.circle").foregroundStyle(MPMMTheme.accent).frame(width: 44, height: 44)
            }
            .accessibilityLabel("その他の操作")
        }
    }

    // MARK: - タブ

    private var tabPicker: some View {
        HStack(spacing: 0) {
            tabButton(title: "文字起こし", tag: 0)
            tabButton(title: "要約", tag: 1)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(MPMMTheme.border).frame(height: 1).zIndex(-1) }
        .background(MPMMTheme.surface)
    }

    private func tabButton(title: String, tag: Int) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { selectedTab = tag }
            isCopied = false
        } label: {
            Text(title)
                .font(.subheadline.weight(selectedTab == tag ? .semibold : .regular))
                .foregroundStyle(selectedTab == tag ? MPMMTheme.textPrimary : MPMMTheme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(selectedTab == tag ? MPMMTheme.accent : .clear).frame(height: 2)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedTab == tag ? .isSelected : [])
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
        if isTranscribing {
            workingPanel(.transcribing)
        } else if let error = viewModel.transcriptionError, transcription?.text?.isEmpty != false {
            errorPanel(title: "文字起こしできませんでした", detail: error.message, retry: error.canRetry ? { viewModel.presentMethodSheet() } : nil)
        } else if recording.statusEnum == .error, !hasTranscript, !isMinutesOnly {
            // FR-15 エラー①：音声を読めない録音（0秒）は、再試行しても成功しない。
            errorPanel(title: "文字起こしできませんでした", detail: recording.lastErrorDetail ?? "もう一度試してください。",
                       retry: recording.duration > 0 ? { viewModel.presentMethodSheet() } : nil)
        } else if let text = transcription?.text, !text.isEmpty {
            if PartialTranscriptStore().contains(recording.id) { partialNotice }
            LazyVStack(alignment: .leading, spacing: 16) {
                if transcription?.isEdited == true {
                    Label("編集済み", systemImage: "pencil").font(.footnote).foregroundStyle(MPMMTheme.textSecondary)
                }
                ForEach(Array(TranscriptParagraphs.split(text).enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(.body)
                        .lineSpacing(8)
                        .foregroundStyle(MPMMTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .textSelection(.enabled)
        } else {
            // 議事録を作っている間に始めると、同じ録音の送信が2つになる（FR-23）。
            StatePanel(symbol: "text.bubble", title: "まだ文字起こししていません",
                       message: isWorking ? "議事録ができた後に、文字起こしもできます。"
                           : summary?.text?.isEmpty == false ? "発言を文字で確かめられます。" : "録音を文字にすると、要約も作れます。") {
                Button("文字起こしを始める") { viewModel.presentMethodSheet() }.buttonStyle(.mpmmPrimary).disabled(isWorking)
            }
        }
    }

    // MARK: - 要約タブ（FR-05 / MarkdownUI）

    private var hasTranscript: Bool { transcription?.text?.isEmpty == false }
    private var isMinutesOnly: Bool { MinutesOnlyStore().contains(recording.id) }

    private var isTranscribing: Bool { viewModel.isTranscribing || recording.statusEnum == .transcribing }

    private var isWorking: Bool { isTranscribing || viewModel.isSummarizing || recording.statusEnum == .summarizing }

    private func summarize(as format: SummaryFormat? = nil) {
        guard let id = recording.id else { return }
        if let format {
            SummaryFormatStore().choose(format, for: id)
            summaryFormat = format
            selectedTab = 1
        }
        Task {
            if hasTranscript {
                await viewModel.startSummarization(recordingId: id, context: viewContext)
            } else {
                await viewModel.startTranscription(method: .minutesOnly, recordingId: id, context: viewContext)
            }
        }
    }

    @ViewBuilder
    private var summaryTabContent: some View {
        if viewModel.isSummarizing || recording.statusEnum == .summarizing {
            workingPanel(.summarizing)
        } else if let error = viewModel.summaryError {
            errorPanel(title: "要約できませんでした", detail: error.message, retry: error.canRetry ? { summarize() } : nil)
        } else if recording.statusEnum == .error, let transcribedText = transcription?.text, !transcribedText.isEmpty,
                  summary?.text?.isEmpty != false {
            // 裏で始まった要約の失敗はviewModelに届かないため、保存された状態から表示する（FR-05）。
            errorPanel(title: "要約できませんでした", detail: recording.lastErrorDetail ?? "もう一度試してください。", retry: { summarize() })
        } else if recording.statusEnum == .error, isMinutesOnly, summary?.text?.isEmpty != false {
            // やり直しも音声を送って料金がかかるため、費用の出るシートを開く（FR-23）。
            errorPanel(title: "要約できませんでした", detail: recording.lastErrorDetail ?? "もう一度試してください。",
                       retry: { viewModel.presentMethodSheet(minutesOnly: true) })
        } else if let text = summary?.text, !text.isEmpty {
            // 「文字起こし済み」のときの理由は、文字起こしのやり直しの失敗（FR-17）。
            if recording.statusEnum == .summarized, let detail = recording.lastErrorDetail { remakeNotice(detail) }
            Markdown(text)
                // FR-05：保存済みの要約を開くだけで、本文に含まれる画像URLへ通信しない。
                .markdownImageProvider(.asset)
                .markdownInlineImageProvider(.asset)
                .markdownTheme(.mpmm)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if isTranscribing {
            // 途中までの文章があっても、やり直している間は要約を始めさせない。
            workingPanel(.transcribing)
        } else if transcription?.text != nil {
            StatePanel(symbol: "text.badge.star", title: "まだ要約していません",
                       message: "文字起こしの文章をGoogleのサーバーに送信して要約します。料金がかかります。") {
                VStack(spacing: 20) {
                    // 押した時点で覚える。「要約を作る」を押す前に裏の要約（FR-18）が始まっても、選んだ形式で作られる。
                    SummaryFormatPicker(selection: Binding { summaryFormat } set: {
                        summaryFormat = $0
                        if let id = recording.id { SummaryFormatStore().choose($0, for: id) }
                    })
                    Button("要約を作る") { summarize(as: summaryFormat) }.buttonStyle(.mpmmPrimary)
                }
            }
        } else {
            StatePanel(symbol: "text.badge.star", title: "まだ要約していません", message: "文字起こしを残さずに、音声から議事録だけを作れます。") {
                Button("議事録だけを作る") { viewModel.presentMethodSheet(minutesOnly: true) }.buttonStyle(.mpmmPrimary)
                    .disabled(recording.duration <= 0)
            }
        }
    }

    // 作り直しの失敗（FR-05）。画面を離れている間の失敗も伝わるよう、閉じるか次に成功するまで残す。
    private func remakeNotice(_ detail: String) -> some View {
        let advice = ErrorAdvice(detail: detail)
        return noticeCard(
            title: "作り直せませんでした",
            message: advice.message.replacingOccurrences(of: "録音は残っています。", with: "") + "今の要約は残っています。",
            needsBalance: advice.needsBalance
        ) {
            Button("閉じる") {
                recording.lastErrorDetail = nil
                try? viewContext.save()
            }
        }
    }

    // 途中までの文字起こし（FR-17）。最後まで文字起こしできるまで残す。
    private var partialNotice: some View {
        let failure = viewModel.transcriptionError?.message
            ?? (recording.statusEnum == .transcribed ? recording.lastErrorDetail : nil)
        return noticeCard(
            title: "途中までの文字起こしです",
            message: PartialTranscriptText.message(failure: failure, hasSummary: summary?.text?.isEmpty == false),
            needsBalance: failure.map { ErrorAdvice(detail: $0).needsBalance } ?? false
        ) {
            Button("文字起こしをやり直す") { viewModel.presentMethodSheet() }.disabled(isWorking)
        }
    }

    private func noticeCard(
        title: String, message: String, needsBalance: Bool, @ViewBuilder action: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(MPMMTheme.errorColor)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(MPMMTheme.textPrimary)
            }
            Text(message)
                .font(.footnote).foregroundStyle(MPMMTheme.textSecondary).lineSpacing(3)
            HStack(spacing: 24) {
                if needsBalance { Link("AI Studioで残高を確認", destination: ErrorAdvice.balanceURL) }
                action()
            }
            .font(.footnote.weight(.semibold))
            .multilineTextAlignment(.leading)
            .foregroundStyle(MPMMTheme.accent)
            .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background(MPMMTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: MPMMTheme.radiusMedium))
        .padding(.bottom, 16)
    }

    // MARK: - 下に固定する操作

    @ViewBuilder
    private var actionBar: some View {
        if selectedTab == 1, let text = summary?.text, !text.isEmpty {
            bar(share: SummaryText.plain(text)) {
                Menu {
                    Button("読みやすい形でコピー", systemImage: "doc.on.doc") { copy(SummaryText.plain(text)) }
                    if let actions = SummaryText.actions(text) {
                        Button("アクションだけコピー", systemImage: "checklist") { copy(actions) }
                    }
                    Button("Markdownのままコピー", systemImage: "number") { copy(text) }
                } label: { copyLabel } primaryAction: {
                    // 押せばすぐコピー。長押しで、ほかの形を選ぶ。
                    copy(SummaryText.plain(text))
                }
                .buttonStyle(MPMMFilledButtonStyle(isPrimary: false, height: 46))
            }
        } else if selectedTab == 0, !isTranscribing, let text = transcription?.text, !text.isEmpty {
            bar(share: text) {
                Button { copy(text) } label: { copyLabel }.buttonStyle(MPMMFilledButtonStyle(isPrimary: false, height: 46))
                Button { isEditingTranscription = true } label: { Label("編集", systemImage: "pencil") }
                    .buttonStyle(MPMMFilledButtonStyle(isPrimary: false, height: 46))
            }
        }
    }

    private var copyLabel: some View {
        Label(isCopied ? "コピー済み" : "コピー", systemImage: isCopied ? "checkmark" : "doc.on.doc")
    }

    private func bar(share: String, @ViewBuilder others: () -> some View) -> some View {
        HStack(spacing: 10) {
            others()
            ShareLink(item: share) { Label("共有", systemImage: "square.and.arrow.up") }
                .buttonStyle(MPMMFilledButtonStyle(height: 46))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(MPMMTheme.background)
        .overlay(alignment: .top) { Rectangle().fill(MPMMTheme.border).frame(height: 1) }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        withAnimation { isCopied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withAnimation { isCopied = false } }
    }

    // MARK: - 処理中・エラー

    private func workingPanel(_ status: RecordingStatus) -> some View {
        VStack(spacing: 24) {
            ProcessSteps(status: status, includesSummary: status == .summarizing || AutoSummarizeService.isEnabled,
                         includesTranscript: status == .transcribing || hasTranscript)
            // FR-22：待つ間の目安は時間で進むため、1秒ごとに読み直す。
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let reading = recording.id.flatMap { progress.reading(for: $0, status: status, at: timeline.date) }
                VStack(spacing: 16) {
                    Text(status == .summarizing ? "要約しています" : "文字起こししています")
                        .font(.headline).foregroundStyle(MPMMTheme.textPrimary)
                        .multilineTextAlignment(.center)
                    if let reading { ProgressMeter(reading: reading) }
                    Text(reading?.note ?? (status == .summarizing
                         ? "終わると、ここに表示されます。"
                         : "オンデバイスなら\(onDeviceEstimate)、クラウドなら1〜2分が目安です。オンデバイスの場合は、終わるまでアプリを開いたままにしてください。"))
                        .font(.subheadline).foregroundStyle(MPMMTheme.textSecondary)
                        .multilineTextAlignment(.center).lineSpacing(4)
                }
            }
            if status == .transcribing, let id = recording.id, progress.isOnDevice(id) {
                Button("クラウドに切り替える") {
                    if CloudTranscriptionService.hasAPIKey { showSwitchAlert = true } else { viewModel.showAPIKeyAlert = true }
                }
                .buttonStyle(MPMMFilledButtonStyle(isPrimary: false))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

    private var onDeviceEstimate: String {
        guard let seconds = TranscriptionEstimator.estimateOnDeviceSeconds(forDurationSeconds: recording.duration) else { return "録音の長さと同じくらい" }
        return "約\(max(1, Int((seconds / 60).rounded())))分"
    }

    private func errorPanel(title: String, detail: String, retry: (() -> Void)?) -> some View {
        let advice = ErrorAdvice(detail: detail)
        return StatePanel(symbol: "exclamationmark.triangle.fill", symbolColor: MPMMTheme.errorColor, title: title, message: advice.message,
                          footnote: advice.code.map { "コード \($0)" }) {
            VStack(spacing: 12) {
                if advice.needsSettings { Button("設定を開く") { showSettings = true }.buttonStyle(.mpmmPrimary) }
                if advice.needsBalance { Link("AI Studioで残高を確認", destination: ErrorAdvice.balanceURL).buttonStyle(.mpmmPrimary) }
                if let retry { Button("もう一度試す", action: retry).buttonStyle(MPMMFilledButtonStyle(isPrimary: !advice.needsSettings && !advice.needsBalance)) }
            }
        }
    }

    // MARK: - 文字起こし保存（FR-08）

    private func saveTranscription(_ text: String) -> Bool {
        guard let t = transcriptions.first else { return false }
        t.text = text
        t.isEdited = true
        do { try viewContext.save(); return true } catch { viewContext.rollback(); return false }
    }
}

// MARK: - 再生コントロール（FR-06）

private struct PlaybackBar: View {
    @ObservedObject var player: PlaybackViewModel
    @State private var isSeeking = false
    @State private var seekPosition: Double = 0

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                skipButton("gobackward.15", label: "15秒戻す") { player.skip(-15) }
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(MPMMTheme.accent)
                        .frame(width: 44, height: 44)
                        .background(MPMMTheme.surfaceElevated, in: Circle())
                }
                .buttonStyle(.mpmmPress)
                .accessibilityLabel(player.isPlaying ? "一時停止" : "再生")
                skipButton("goforward.15", label: "15秒進める") { player.skip(15) }
                VStack(spacing: 0) {
                    Slider(value: $seekPosition, in: 0...1) { editing in
                        isSeeking = editing
                        if !editing { player.seek(to: seekPosition) }
                    }
                    .tint(MPMMTheme.accent)
                    .accessibilityLabel("再生位置")
                    .accessibilityValue(player.time(at: seekPosition))
                    HStack {
                        Text(player.time(at: seekPosition))
                        Spacer()
                        Text(player.totalTime)
                    }
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(MPMMTheme.textSecondary)
                }
                .padding(.leading, 8)
                .padding(.trailing, 4)
            }
            .disabled(player.loadError)
            if player.loadError {
                Text("音声ファイルを読み込めませんでした。")
                    .font(.caption)
                    .foregroundStyle(MPMMTheme.errorColor)
            }
        }
        .onChange(of: player.position, initial: true) { _, position in
            if !isSeeking { seekPosition = position }
        }
    }

    private func skipButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19))
                .foregroundStyle(MPMMTheme.textPrimary)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.mpmmPress)
        .accessibilityLabel(label)
    }
}
