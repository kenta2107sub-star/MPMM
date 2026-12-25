import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var usageTracker = UsageTracker.shared

    @State private var autoTranscribe = true
    @State private var autoSummarize = true
    @State private var apiKeyText = ""
    @State private var showAPIKey = false
    @State private var isSaved = false
    @State private var saveError = false
    @State private var showResetUsageAlert = false

    var body: some View {
        NavigationStack {
            Form {
                // MARK: 自動処理（FR-10）
                Section {
                    Toggle("録音後に文字起こしの方法を選ぶ", isOn: $autoTranscribe)
                        .tint(MPMMTheme.accent)
                        .onChange(of: autoTranscribe) { _, newValue in
                            UserDefaults.standard.set(newValue, forKey: "autoTranscribe")
                            if !newValue {
                                autoSummarize = false
                                UserDefaults.standard.set(false, forKey: "autoSummarize")
                            }
                        }

                    Toggle("文字起こしの後に自動で要約する", isOn: $autoSummarize)
                        .tint(MPMMTheme.accent)
                        .disabled(!autoTranscribe)
                        .onChange(of: autoSummarize) { _, newValue in
                            UserDefaults.standard.set(newValue, forKey: "autoSummarize")
                        }
                } header: {
                    Text("自動処理")
                } footer: {
                    if !autoTranscribe {
                        Text("録音を止めても何も始まりません。文字起こしは、録音を開いて始めます。")
                            .foregroundStyle(MPMMTheme.accent)
                    } else {
                        Text("録音を止めると、文字起こしの方法を選ぶ画面が出ます。要約では、文字起こしの文章をGoogleのサーバーに送信し、料金がかかります。")
                            .foregroundStyle(MPMMTheme.textSecondary)
                    }
                }
                .listRowBackground(MPMMTheme.surface)

                // MARK: Gemini APIキー（FR-11 / NF-02）
                Section {
                    HStack {
                        Group {
                            if scenePhase == .active && showAPIKey {
                                TextField("AIza...", text: $apiKeyText)
                            } else {
                                SecureField("AIza...", text: $apiKeyText)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        Button {
                            showAPIKey.toggle()
                        } label: {
                            Image(systemName: showAPIKey ? "eye.slash" : "eye")
                                .foregroundStyle(MPMMTheme.textSecondary)
                        }
                    }

                    Button {
                        saveAPIKey()
                    } label: {
                        HStack {
                            Spacer()
                            if isSaved {
                                Text("保存しました ✓")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(MPMMTheme.success)
                            } else {
                                Text("保存")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? MPMMTheme.textTertiary : MPMMTheme.accent)
                            }
                            Spacer()
                        }
                    }
                    .disabled(apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Gemini APIキー")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("APIキーはKeychainに安全に保存されます。コードには保存されません。")
                        if saveError {
                            Text("APIキーの保存に失敗しました。")
                                .foregroundStyle(MPMMTheme.danger)
                        }
                    }
                    .foregroundStyle(MPMMTheme.textSecondary)
                }
                .listRowBackground(MPMMTheme.surface)

                // MARK: Gemini API利用料金（概算）
                Section {
                    HStack {
                        Text("累計利用料金")
                        Spacer()
                        Text(usageTracker.formattedCostJPY)
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundStyle(MPMMTheme.textPrimary)
                    }
                    Link(destination: ErrorAdvice.balanceURL) {
                        HStack {
                            Text("AI Studioで残高を確認")
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.footnote).accessibilityHidden(true)
                        }
                        .foregroundStyle(MPMMTheme.accent)
                    }
                    Button(role: .destructive) {
                        showResetUsageAlert = true
                    } label: {
                        Text("集計をリセット")
                    }
                    .disabled(usageTracker.totalInputTokens == 0 && usageTracker.totalOutputTokens == 0)
                } header: {
                    Text("Gemini API利用料金")
                } footer: {
                    Text("このアプリ内でのトークン使用量から概算した金額です（1ドル=160円換算）。Google側の実際の請求額とは一致しない場合があります。")
                        .foregroundStyle(MPMMTheme.textSecondary)
                }
                .listRowBackground(MPMMTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(MPMMTheme.background.ignoresSafeArea())
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(MPMMTheme.textSecondary)
                    }
                }
            }
            .alert("集計をリセットしますか？", isPresented: $showResetUsageAlert) {
                Button("リセット", role: .destructive) {
                    usageTracker.reset()
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("累計トークン数と概算金額の記録を消去します。")
            }
            .onAppear {
                loadSettings()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase != .active {
                    showAPIKey = false
                }
            }
        }
    }

    // MARK: - 設定の読み込み

    private func loadSettings() {
        let ud = UserDefaults.standard
        if let v = ud.object(forKey: "autoTranscribe") as? Bool { autoTranscribe = v }
        if let v = ud.object(forKey: "autoSummarize") as? Bool { autoSummarize = v }
        apiKeyText = KeychainService.load(key: "GeminiAPIKey") ?? ""
    }

    // MARK: - APIキー保存（NF-02）

    private func saveAPIKey() {
        do {
            try KeychainService.save(key: "GeminiAPIKey", value: apiKeyText)
            saveError = false
            isSaved = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                isSaved = false
            }
        } catch {
            saveError = true
        }
    }
}
