import SwiftUI

struct RecordingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext
    @EnvironmentObject private var transcriptionService: TranscriptionService

    @StateObject private var viewModel = RecordingViewModel()
    @State private var needsAPIKey = false
    @State private var showAPIKeyAlert = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Spacer()

                // 経過時間
                Text(viewModel.formattedElapsed)
                    .font(.mpmmMono(52, weight: .thin))
                    .foregroundStyle(viewModel.isRecording ? MPMMTheme.textPrimary : MPMMTheme.textSecondary)
                    .padding(.bottom, 40)

                // 波形
                waveform
                    .padding(.bottom, 48)

                // 一時停止 / 再開 + 停止ボタン
                HStack(spacing: 40) {
                    pauseResumeButton
                    stopButton
                }

                Spacer()

            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MPMMTheme.background.ignoresSafeArea())
            .navigationTitle(viewModel.isPaused ? "一時停止中" : (viewModel.isRecording ? "録音中" : "完了"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if viewModel.isRecording {
                        Button("キャンセル") {
                            Task {
                                await viewModel.cancelRecording(context: viewContext)
                                dismiss()
                            }
                        }
                        .foregroundStyle(MPMMTheme.danger)
                    }
                }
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
                if needsAPIKey { showAPIKeyAlert = true } else { dismiss() }
            }) {
                TranscriptionMethodSheetView(
                    durationSeconds: viewModel.pendingDuration,
                    dismissLabel: "あとで"
                ) { method in
                    if method == .cloud, !CloudTranscriptionService.hasAPIKey {
                        needsAPIKey = true
                        return
                    }
                    viewModel.startBackgroundTranscription(method: method, context: viewContext)
                }
            }
        }
    }

    // MARK: - 波形

    private var waveform: some View {
        HStack(spacing: 5) {
            ForEach(0..<8, id: \.self) { i in
                RoundedRectangle(cornerRadius: 3)
                    .fill(MPMMTheme.accent.opacity(viewModel.isRecording ? 1 : 0.3))
                    .frame(width: 6, height: max(8, CGFloat(viewModel.waveformLevels[i]) * 60))
                    .animation(.easeInOut(duration: 0.2), value: viewModel.waveformLevels[i])
            }
        }
        .frame(height: 64)
    }

    // MARK: - 一時停止 / 再開ボタン（FR-13）

    private var pauseResumeButton: some View {
        Button {
            if viewModel.isPaused {
                viewModel.resumeRecording()
            } else {
                viewModel.pauseRecording()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(MPMMTheme.surface)
                    .overlay(Circle().stroke(MPMMTheme.border, lineWidth: 1))
                    .frame(width: 72, height: 72)
                Image(systemName: viewModel.isPaused ? "play.fill" : "pause.fill")
                    .font(.title2)
                    .foregroundStyle(MPMMTheme.accent)
            }
        }
        .buttonStyle(.mpmmPress)
        .disabled(!viewModel.isRecording && !viewModel.isPaused)
        .opacity((viewModel.isRecording || viewModel.isPaused) ? 1 : 0.3)
    }

    // MARK: - 停止ボタン

    private var stopButton: some View {
        Button {
            Task {
                let showingSheet = await viewModel.stopRecording(context: viewContext)
                if !showingSheet && viewModel.error == nil {
                    dismiss()
                }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(MPMMTheme.danger)
                    .frame(width: 72, height: 72)
                    .shadow(color: MPMMTheme.danger.opacity(0.4), radius: 10, x: 0, y: 4)
                Image(systemName: "stop.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.mpmmPress)
        .disabled(!viewModel.isRecording && !viewModel.isPaused)
        .opacity((viewModel.isRecording || viewModel.isPaused) ? 1 : 0.3)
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
