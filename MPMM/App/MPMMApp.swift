import SwiftUI

// FR-17：background URLSessionがアプリ終了後に転送を完了した場合、iOSはこのAppDelegateを介してアプリを起動する
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            // アプリが完全終了した状態でこの経路から再起動された場合、SwiftUIの.taskが
            // 実行される保証がなく、reattachSession()未実行のままdidCompleteWithErrorが
            // 発火するとpendingTasksが空でレスポンスが握りつぶされる（課金だけ発生する）。
            // ここで確実に復元してからcompletionHandlerを受け取る
            CloudTranscriptionService.shared.reattachSession()
            CloudTranscriptionService.shared.backgroundCompletionHandler = completionHandler
        }
    }
}

@main
struct MPMMApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    let persistenceController = PersistenceController.shared
    @StateObject private var transcriptionService = TranscriptionService.shared
    @State private var initError: Error? = nil

    init() {
        MPMMTheme.applyGlobalAppearance()
        RecordingSyncService.shared.activateSession()  // Apple Watchからのファイル転送受信を有効化（FR-20）
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.managedObjectContext, persistenceController.viewContext)
                .environmentObject(transcriptionService)
                .preferredColorScheme(.dark)
                .tint(MPMMTheme.accent)
                .task {
                    // FR-17：backgroundセッションを再接続し、進行中の転送イベントを受け取れるようにする
                    CloudTranscriptionService.shared.reattachSession()
                    await RecordingRecoveryService.recoverStuckStatuses(context: persistenceController.viewContext)
                    // コードレビュー🟡4対応：転送完了イベントが届かず残り続けたPendingUploadsの孤立ファイルを掃除する
                    CloudTranscriptionService.cleanupOrphanedPendingUploads()
                    // FR-21：共有シート（Share Extension）経由でインポート待ちの音声ファイルを取り込む
                    await PendingImportService.importPendingFiles(context: persistenceController.viewContext)
                    // FR-18：クラウド文字起こし完了後、連鎖実行されなかった要約を拾って実行する
                    await AutoSummarizeService.summarizePendingTranscriptions(context: persistenceController.viewContext)
                    do {
                        try await transcriptionService.initialize()
                    } catch {
                        initError = error
                    }
                }
                .onOpenURL { url in
                    if url.scheme == "mpmm", url.host == "startRecording" {
                        NotificationCenter.default.post(name: .mpmmStartRecording, object: nil)
                    }
                }
                .alert("モデルの読み込みに失敗しました", isPresented: .constant(initError != nil)) {
                    Button("OK") { initError = nil }
                } message: {
                    Text("ネットワーク接続を確認し、アプリを再起動してください。")
                }
                .overlay {
                    if transcriptionService.isInitializing {
                        ZStack {
                            Color.black.opacity(0.4).ignoresSafeArea()
                            VStack(spacing: 16) {
                                ProgressView()
                                    .tint(.white)
                                Text("音声認識モデルを準備中...\n(初回は数分かかる場合があります)")
                                    .foregroundStyle(.white)
                                    .font(.subheadline)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    }
                }
        }
    }
}
