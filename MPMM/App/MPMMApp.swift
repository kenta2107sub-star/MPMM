import SwiftUI

// FR-17：background URLSessionがアプリ終了後に転送を完了した場合、iOSはこのAppDelegateを介してアプリを起動する
final class AppDelegate: NSObject, UIApplicationDelegate {
    @MainActor
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        // FR-17：イベント配信の再開前にハンドラを登録する。再接続はSwiftUIの描画に依存しない。
        CloudTranscriptionService.shared.backgroundCompletionHandler = completionHandler
        CloudTranscriptionService.shared.reattachSession()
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
        // FR-12：新しい録音を受け付ける前に、前回中断された削除を再開する。
        PendingRecordingDeletions().recover(in: persistenceController.viewContext)
        // FR-12：変換の途中で終了して残った、音声の写しを消す。
        RecordingFinalizer.removeLeftovers()
        // FR-15：同じく録音を受け付ける前に、録音中のまま終了した行を復旧する。
        RecordingRecoveryService.recoverInterruptedRecordings(in: persistenceController.viewContext)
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
                    // FR-19：前回の録音中にアプリが終了していた場合、残ったLive Activityを片付ける
                    await RecordingViewModel.endOrphanedLiveActivities()
                    // FR-17：backgroundセッションを再接続し、進行中の転送イベントを受け取れるようにする
                    let uploadingIds = await CloudTranscriptionService.shared.activeRecordingIds()
                    await RecordingRecoveryService.recoverStuckStatuses(
                        context: persistenceController.viewContext, uploadingRecordingIds: uploadingIds
                    )
                    // FR-22：前回の起動から続いている送信の進み具合だけを残し、送った量を読み直す
                    ProcessingProgressTracker.shared.dropCloudRuns(except: uploadingIds)
                    await CloudTranscriptionService.shared.refreshUploadProgress()
                    AutoSummarizeService.didFinishLaunchRecovery = true
                    // FR-12：録音を消した直後に終了していた場合に備え、録音のない送信を取り消す
                    await CloudTranscriptionService.shared.cancelOrphanedUploads(context: persistenceController.viewContext)
                    // コードレビュー🟡4対応：転送完了イベントが届かず残り続けたPendingUploadsの孤立ファイルを掃除する
                    CloudTranscriptionService.cleanupOrphanedPendingUploads()
                    // FR-05：削除された録音の、要約の形式の記憶を消す。途中までの文字起こしの印（FR-17）も同じ
                    SummaryFormatStore().removeDeletedRecordings(context: persistenceController.viewContext)
                    PartialTranscriptStore().removeDeletedRecordings(context: persistenceController.viewContext)
                    MinutesOnlyStore().removeDeletedRecordings(context: persistenceController.viewContext)
                    // FR-21：共有シート（Share Extension）経由でインポート待ちの音声ファイルを取り込む
                    await PendingImportService.importPendingFiles(context: persistenceController.viewContext)
                    // FR-15・FR-21：異常終了で残った録音や、取り込んだADTSの音声を、長さが正しく出るm4aへ直す
                    await RecordingFinalizer.finalizeAll(in: RecordingFileLocation.recordingsDirectory) {
                        AudioRecorderService.shared.isRecording(to: $0)
                    }
                    // FR-18：クラウド文字起こし完了後、連鎖実行されなかった要約を拾って実行する
                    await AutoSummarizeService.summarizePendingTranscriptions(context: persistenceController.viewContext)
                    do {
                        try await transcriptionService.initialize()
                    } catch {
                        initError = error
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    // FR-22：裏にいる間に進んだ送信の量を読み直す
                    Task { await CloudTranscriptionService.shared.refreshUploadProgress() }
                    // FR-18：ロック中や他のアプリの使用中に終わった文字起こしを、戻ったときに要約する
                    Task {
                        await AutoSummarizeService.summarizePendingTranscriptions(context: persistenceController.viewContext)
                    }
                }
                .onOpenURL { url in
                    // FR-11：ウィジェットのタップだけを受け取る。Info.plistにURLスキームを登録すると、
                    // 他のアプリやWebページからも録音を始められるため、登録しない。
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
