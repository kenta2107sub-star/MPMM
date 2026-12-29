import SwiftUI

struct RecordingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext
    @EnvironmentObject private var transcriptionService: TranscriptionService

    @StateObject private var viewModel: RecordingViewModel

    init(viewModel: RecordingViewModel? = nil) {
        _viewModel = StateObject(wrappedValue: viewModel ?? RecordingViewModel())
    }

    @State private var needsAPIKey = false
    @State private var showDiscard = false
    @State private var name = ""
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize: CGFloat = 64
    @State private var showAPIKeyAlert = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Spacer(minLength: 24)
                stateLabel.padding(.bottom, 28)

                Text(viewModel.formattedElapsed)
                    .font(.system(size: clockSize, weight: .light, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(viewModel.isPaused ? MPMMTheme.textSecondary : MPMMTheme.textPrimary)
                    .padding(.bottom, 36)

                waveform
                Spacer(minLength: 24)

                // 一覧の録音ボタンと同じ高さに置き、親指で届くようにする。
                HStack(alignment: .top, spacing: 56) {
                    pauseResumeButton
                    stopButton
                }
                .padding(.bottom, 24)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MPMMTheme.background.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if viewModel.isRecording {
                        // 赤は「停止して保存」だけに使う。破棄は必ず確かめる。
                        Button("破棄") { showDiscard = true }
                            .foregroundStyle(MPMMTheme.textSecondary)
                    } else if isFinished {
                        // 確認を閉じる動きと重なってアラートや画面の終了が出なくても、自分で閉じられるようにする。
                        Button("閉じる") { dismiss() }
                            .foregroundStyle(MPMMTheme.textSecondary)
                    }
                }
            }
            // FR-01：確認の間も録音は続ける。
            .confirmationDialog("この録音を破棄しますか？", isPresented: $showDiscard, titleVisibility: .visible) {
                Button("保存して終了") { stop() }
                Button("破棄する", role: .destructive) {
                    Task {
                        await viewModel.cancelRecording(context: viewContext)
                        dismiss()
                    }
                }
                Button("録音を続ける", role: .cancel) {}
            } message: {
                Text("ここまでの \(viewModel.formattedElapsed) の録音が消えます。元に戻せません。")
            }
            // FR-01：マイク権限エラーアラート
            .alert("マイクの使用を許可してください", isPresented: permissionDeniedBinding) {
                Button("設定を開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                    dismiss()
                }
                Button("キャンセル", role: .cancel) { dismiss() }
            } message: {
                Text("設定 > MPMM > マイク から許可できます。")
            }
            .alert("録音エラー", isPresented: startFailedBinding) {
                Button("閉じる", role: .cancel) { dismiss() }
            } message: {
                Text("録音の開始に失敗しました。もう一度お試しください。")
            }
            // FR-02 エラー①：録音データなし
            .alert("録音データがありません", isPresented: durationZeroBinding) {
                Button("OK", role: .cancel) { dismiss() }
            } message: {
                Text("録音が短すぎます。もう一度お試しください。")
            }
            // FR-02 エラー②：着信などによる中断
            .alert("録音を終了しました", isPresented: interruptedBinding) {
                Button("OK", role: .cancel) { dismiss() }
            } message: {
                Text("着信などで録音が中断されたため、ここまでの録音を保存しました。")
            }
            // FR-17 エラー③：クラウド方式を選んだがAPIキーが未設定
            .alert("Gemini APIキーが未設定です", isPresented: $showAPIKeyAlert) {
                Button("設定を開く") { showSettings = true }
                Button("キャンセル", role: .cancel) { dismiss() }
            } message: {
                Text("設定画面でAPIキーを入力してください。")
            }
            .sheet(isPresented: $showSettings, onDismiss: { dismiss() }) {
                SettingsView()
            }
            .task {
                await viewModel.startRecording(context: viewContext)
                if !viewModel.isRecording && viewModel.error == nil {
                    dismiss()
                }
            }
            // 確認中に着信などで録音が終わったら、確認を閉じて結果のアラートを出せるようにする。
            .onChange(of: viewModel.isRecording) { _, isRecording in
                if !isRecording { showDiscard = false }
            }
            .onDisappear {
                // 万が一録音中・一時停止中のまま閉じた場合は停止（方式選択シートは出さない）
                if viewModel.isRecording || viewModel.isPaused {
                    Task { await viewModel.stopRecording(context: viewContext, presentMethodChoice: false) }
                }
            }
            .onChange(of: viewModel.shouldDismissAfterExternalStop) { _, shouldDismiss in
                // FR-19：Live Activityの停止ボタンなど、この画面のボタンを経由せず録音が終了した場合、
                // 画面を閉じる手段が他にないためここで検知して閉じる
                if shouldDismiss { dismiss() }
            }
            .sheet(isPresented: $viewModel.shouldShowMethodSheet, onDismiss: {
                viewModel.namePendingRecording(name, context: viewContext)
                if needsAPIKey { showAPIKeyAlert = true } else { dismiss() }
            }) {
                TranscriptionMethodSheetView(
                    durationSeconds: viewModel.pendingDuration,
                    dismissLabel: "あとで",
                    name: $name,
                    recentNames: RecordingViewModel.recentNames(context: viewContext)
                ) { method, format in
                    if let format, let id = viewModel.pendingRecordingId { SummaryFormatStore().choose(format, for: id) }
                    if method != .onDevice, !CloudTranscriptionService.hasAPIKey {
                        needsAPIKey = true
                        return
                    }
                    viewModel.startBackgroundTranscription(method: method, context: viewContext)
                }
            }
        }
    }

    // MARK: - いまの状態

    @ViewBuilder
    private var stateLabel: some View {
        if viewModel.isPaused {
            Label("一時停止中 — 録音されていません", systemImage: "pause.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MPMMTheme.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .overlay(Capsule().stroke(MPMMTheme.accent, lineWidth: 1.5))
        } else {
            HStack(spacing: 8) {
                Circle().fill(viewModel.isRecording ? MPMMTheme.danger : MPMMTheme.textTertiary).frame(width: 10, height: 10)
                Text(stateText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MPMMTheme.textPrimary)
            }
            .padding(.vertical, 9)
        }
    }

    // 録音が終わり、この画面ですることが残っていない。
    private var isFinished: Bool { viewModel.error != nil || viewModel.shouldDismissAfterExternalStop }

    private var stateText: String {
        if viewModel.isRecording { return "録音中" }
        if viewModel.shouldShowMethodSheet || isFinished { return "録音を終了しました" }
        return viewModel.elapsedSeconds > 0 ? "保存しています" : "準備しています"
    }

    // MARK: - 音量の履歴（FR-01）

    private var waveform: some View {
        HStack(spacing: 3) {
            ForEach(Array(viewModel.waveformLevels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(level > 0 ? MPMMTheme.accent : MPMMTheme.textTertiary)
                    .frame(width: 3, height: max(3, CGFloat(level) * 88))
            }
        }
        .frame(height: 88)
        .opacity(viewModel.isPaused ? 0.35 : 1)
        .accessibilityHidden(true)
    }

    // MARK: - 操作

    private func stop() {
        Task {
            let showingSheet = await viewModel.stopRecording(context: viewContext)
            if !showingSheet && viewModel.error == nil {
                dismiss()
            }
        }
    }

    private var canControl: Bool { viewModel.isRecording || viewModel.isPaused }

    private func control(_ name: String, symbol: String, fill: Color, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(tint)
                    .frame(width: 76, height: 76)
                    .background(fill, in: Circle())
                Text(name).font(.footnote.weight(.medium)).foregroundStyle(MPMMTheme.textPrimary)
            }
        }
        .buttonStyle(.mpmmPress)
        .disabled(!canControl)
        .opacity(canControl ? 1 : 0.3)
    }

    // 一時停止中は、再開を塗りにして次の操作を示す（FR-13）
    private var pauseResumeButton: some View {
        control(viewModel.isPaused ? "再開" : "一時停止",
                symbol: viewModel.isPaused ? "play.fill" : "pause.fill",
                fill: viewModel.isPaused ? MPMMTheme.accent : MPMMTheme.surfaceElevated,
                tint: viewModel.isPaused ? MPMMTheme.background : MPMMTheme.accent) {
            if viewModel.isPaused { viewModel.resumeRecording() } else { viewModel.pauseRecording() }
        }
    }

    private var stopButton: some View {
        control("停止して保存", symbol: "stop.fill", fill: MPMMTheme.danger, tint: .white) { stop() }
    }

    // MARK: - エラー Binding

    private var permissionDeniedBinding: Binding<Bool> {
        Binding(
            get: { viewModel.error == .permissionDenied },
            set: { if !$0 { viewModel.error = nil } }
        )
    }

    private var durationZeroBinding: Binding<Bool> {
        Binding(
            get: { viewModel.error == .durationZero },
            set: { if !$0 { viewModel.error = nil } }
        )
    }

    private var interruptedBinding: Binding<Bool> {
        Binding(
            get: { viewModel.error == .interrupted },
            set: { if !$0 { viewModel.error = nil } }
        )
    }

    private var startFailedBinding: Binding<Bool> {
        Binding(
            get: {
                if case .startFailed = viewModel.error { return true }
                return false
            },
            set: { if !$0 { viewModel.error = nil } }
        )
    }
}
