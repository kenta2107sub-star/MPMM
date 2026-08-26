import Foundation
import CoreData
import UIKit

// MARK: - クラウド文字起こし（FR-17）
//
// background URLSessionを使い、アプリがバックグラウンド・終了状態でも
// Gemini APIへの音声アップロードと結果取得を継続する。
// 音声ファイルはユーザーがFR-16でクラウド方式を明示的に選択した場合のみ送信する（NF-02）。

enum CloudTranscriptionError: Error {
    case apiKeyMissing
    case fileNotFound(String)
    case fileTooLargeForInline  // 100MB超（Gemini APIのインラインデータ上限。公式ドキュメントで確認済み：2026-07-19）
}

@MainActor
final class CloudTranscriptionService: NSObject, ObservableObject {
    static let shared = CloudTranscriptionService()

    private let endpoint = "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent"
    private let inlineSizeLimit = 100_000_000  // 100MB（Gemini APIのインラインデータ上限。公式ドキュメントで確認済み：2026-07-19）

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.hoshikenta.MPMM.cloudTranscription")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    // taskIdentifier ごとに録音IDとレスポンスデータを紐付ける（デリゲートコールバックはtaskIdentifier単位のため）
    private var pendingTasks: [Int: UUID] = [:]
    private var receivedData: [Int: Data] = [:]
    private var pendingFileURLs: [Int: URL] = [:]

    /// AppDelegate側で保存したcompletionHandler。バックグラウンドイベント処理完了時に呼び出す
    var backgroundCompletionHandler: (() -> Void)?

    // taskIdentifier→recordingIdのマッピングをUserDefaultsに永続化するキー。
    // pendingTasksはプロセスのメモリ上にしか存在しないため、アプリが完全終了した状態で
    // background URLSessionの転送が完了しhandleEventsForBackgroundURLSession経由で
    // 再起動された場合、新しいプロセスのpendingTasksは空になり、どのRecordingへの結果か
    // 判別できず結果が握りつぶされてしまう（NF-06「プロセス終了に対して堅牢」という要件を満たせない）。
    // これを防ぐため、taskを開始した時点でこのマッピングも永続化し、reattachSession()で読み戻す。
    private static let pendingTasksDefaultsKey = "cloudTranscriptionPendingTasks"

    private override init() {
        super.init()
    }

    /// アプリ起動時に呼び出し、backgroundセッションを再接続する（進行中の転送イベントを受け取れるようにする）
    /// プロセス終了後の再起動でもtaskIdentifier→recordingIdの対応が取れるよう、
    /// UserDefaultsに永続化しておいたマッピングをsession生成前に読み戻す
    func reattachSession() {
        restorePendingTasks()
        _ = session
    }

    private func restorePendingTasks() {
        guard let saved = UserDefaults.standard.dictionary(forKey: Self.pendingTasksDefaultsKey) as? [String: String] else { return }
        for (taskIdKey, recordingIdString) in saved {
            guard let taskId = Int(taskIdKey), let recordingId = UUID(uuidString: recordingIdString) else { continue }
            pendingTasks[taskId] = recordingId
        }
    }

    private func persistPendingTasks() {
        let dict = Dictionary(uniqueKeysWithValues: pendingTasks.map { (String($0.key), $0.value.uuidString) })
        UserDefaults.standard.set(dict, forKey: Self.pendingTasksDefaultsKey)
    }

    // アップロード用一時ファイルの保存先。tmpディレクトリはバックグラウンド中に消去される場合があるため使わない
    private static func pendingUploadsDirectory() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PendingUploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // NF-02：音声データ（base64エンコード済み）を含む一時ファイルのため、
        // Documents配下の音声ファイル本体（AudioRecorderService）と同様にiCloud/iTunesバックアップ対象から除外する
        var dirURL = dir
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? dirURL.setResourceValues(resourceValues)
        return dir
    }

    // MARK: - 孤立した一時ファイルの掃除（起動時。コードレビュー🟡4対応）
    // 転送完了イベントが何らかの理由で二度と届かなかった場合、PendingUploads内の
    // 一時ファイルが削除されずに残り続ける可能性がある（pendingFileURLsはプロセスをまたいで
    // 永続化されないため、プロセス再起動をまたいだタスクの完了時は精密な削除ができない）。
    // 1時間以上前に作成されたファイルは正常なフローでは既に削除済みのはずのため、
    // 安全に孤立ファイルとみなして削除する（FR-16の推定時間は1〜2分程度であり、1時間は十分安全側）
    static func cleanupOrphanedPendingUploads() {
        let dir = pendingUploadsDirectory()
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.creationDateKey]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        for file in files {
            guard let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  created < cutoff else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - クラウド文字起こし開始（FR-17）
    func transcribe(recordingId: UUID, context: NSManagedObjectContext) async throws {
        guard let apiKey = KeychainService.load(key: "GeminiAPIKey"), !apiKey.isEmpty else {
            throw CloudTranscriptionError.apiKeyMissing
        }
        guard let recording = await Self.fetchRecording(recordingId, context: context) else { return }
        let filePath = recording.filePath ?? ""
        guard let audioData = FileManager.default.contents(atPath: filePath) else {
            await updateStatus(.error, detail: "音声ファイルが見つかりません。", recordingId: recordingId, context: context)
            throw CloudTranscriptionError.fileNotFound(filePath)
        }
        guard audioData.count <= inlineSizeLimit else {
            await updateStatus(.error, detail: "音声ファイルのサイズが上限を超えています。", recordingId: recordingId, context: context)
            throw CloudTranscriptionError.fileTooLargeForInline
        }

        await updateStatus(.transcribing, recordingId: recordingId, context: context)

        let base64Audio = audioData.base64EncodedString()
        let body: [String: Any] = [
            "contents": [[
                "parts": [
                    ["text": "この音声を一字一句正確に日本語で文字起こししてください。話者の発言以外の説明・注釈は含めないでください。"],
                    ["inline_data": ["mime_type": "audio/mp4", "data": base64Audio]]
                ]
            ]],
            // thinkingBudget: 0 でthinkingを無効化する。文字起こしは推論不要なタスクであり、
            // 実測でthinking有効時は無効時の約1.7倍のトークンを消費することを確認済み
            "generationConfig": [
                "thinkingConfig": ["thinkingBudget": 0]
            ]
        ]
        guard let url = URL(string: "\(endpoint)?key=\(apiKey)"),
              let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            await updateStatus(.error, detail: "リクエストの作成に失敗しました。", recordingId: recordingId, context: context)
            throw URLError(.badURL)
        }

        // background URLSessionはHTTP bodyを直接持てないため、一時ファイルに書き出してuploadTask(with:fromFile:)を使う
        // tmpディレクトリではなく永続領域（PendingUploads）に置く（バックグラウンド中の消去を避けるため）
        let fileURL = Self.pendingUploadsDirectory().appendingPathComponent(UUID().uuidString)
        try httpBody.write(to: fileURL)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let task = session.uploadTask(with: request, fromFile: fileURL)
        pendingTasks[task.taskIdentifier] = recordingId
        receivedData[task.taskIdentifier] = Data()
        pendingFileURLs[task.taskIdentifier] = fileURL
        persistPendingTasks()
        task.resume()
    }

    private static func fetchRecording(_ recordingId: UUID, context: NSManagedObjectContext) async -> Recording? {
        await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
            req.fetchLimit = 1
            return try? context.fetch(req).first
        }
    }

    // detailを指定した場合はRecording.lastErrorDetailに保存する（コードレビュー🟡1対応）。
    // 指定しない場合（既定値nil）はエラー以外の状態への遷移とみなし、前回のエラー詳細をクリアする
    private func updateStatus(_ status: RecordingStatus, detail: String? = nil, recordingId: UUID, context: NSManagedObjectContext) async {
        await context.perform {
            guard let recording = self.fetchRecordingSync(recordingId, context: context) else { return }
            recording.status = status.rawValue
            recording.lastErrorDetail = detail
            try? context.save()
        }
    }

    private func fetchRecordingSync(_ recordingId: UUID, context: NSManagedObjectContext) -> Recording? {
        let req = NSFetchRequest<Recording>(entityName: "Recording")
        req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
        req.fetchLimit = 1
        return try? context.fetch(req).first
    }

    // MARK: - レスポンス保存（成功時）
    // 自動要約の連鎖判定（FR-18参照）：アプリが実際にフォアグラウンドで動作中（.active）の場合のみ
    // ここで連鎖実行する（SummarizationService側にbeginBackgroundTaskがあるため画面ロック程度には耐える）。
    // バックグラウンド起動された処理中（.background/.inactive）の場合は連鎖せず、次回起動時のFR-18に委ねる。
    // 理由：background URLSessionの転送完了イベントはアプリプロセスが再起動直後・短時間しか
    // 生存できない状態のことがあり、そこから複数回のGemini呼び出しを伴う要約を連鎖させるのはリスクが高い
    private func handleSuccess(recordingId: UUID, text: String) async {
        // 単一のcontextしか使わないアプリのため、シングルトンのcontextプロパティで
        // 呼び出し間を跨いで受け渡すのではなく、都度PersistenceController.sharedを直接参照する
        // （コードレビュー🟡2対応：複数コンテキストが同時に走った場合の設計上の罠を解消）
        let context = PersistenceController.shared.viewContext
        await context.perform {
            guard let recording = self.fetchRecordingSync(recordingId, context: context) else { return }
            if let existing = Transcription.fetch(for: recordingId, context: context) {
                existing.text = text
                existing.isEdited = false
                existing.createdAt = Date()
            } else {
                let t = Transcription(context: context)
                t.id = UUID()
                t.recordingId = recordingId
                t.text = text
                t.createdAt = Date()
                t.isEdited = false
            }
            recording.status = RecordingStatus.transcribed.rawValue
            recording.lastErrorDetail = nil
            try? context.save()
        }

        guard UIApplication.shared.applicationState == .active else { return }
        let autoSummarize = UserDefaults.standard.object(forKey: "autoSummarize") as? Bool ?? true
        guard autoSummarize else { return }
        try? await SummarizationService.shared.summarize(recordingId: recordingId, context: context)
    }

    private func handleFailure(recordingId: UUID, detail: String) async {
        let context = PersistenceController.shared.viewContext
        await updateStatus(.error, detail: detail, recordingId: recordingId, context: context)
    }
}

// MARK: - URLSessionDataDelegate / URLSessionTaskDelegate

extension CloudTranscriptionService: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        Task { @MainActor in
            receivedData[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor in
            let taskId = task.taskIdentifier
            guard let recordingId = pendingTasks[taskId] else { return }
            defer {
                pendingTasks[taskId] = nil
                receivedData[taskId] = nil
                if let fileURL = pendingFileURLs[taskId] {
                    try? FileManager.default.removeItem(at: fileURL)
                    pendingFileURLs[taskId] = nil
                }
                persistPendingTasks()
            }

            let statusCode = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            if let error {
                print("[Gemini Audio Error]: \(error.localizedDescription)")
                await handleFailure(recordingId: recordingId, detail: "クラウド文字起こしに失敗しました。もう一度試してください。")
                return
            }
            guard statusCode == 200, let data = receivedData[taskId] else {
                print("[Gemini Audio Error]: statusCode=\(statusCode)")
                await handleFailure(recordingId: recordingId, detail: "クラウド文字起こしに失敗しました（エラーコード: \(statusCode)）。もう一度試してください。")
                return
            }
            do {
                let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
                guard let text = decoded.candidates.first?.content.parts.first?.text else {
                    await handleFailure(recordingId: recordingId, detail: "クラウド文字起こしの結果を取得できませんでした。もう一度試してください。")
                    return
                }
                if let usage = decoded.usageMetadata {
                    UsageTracker.shared.record(
                        inputTokens: usage.promptTokenCount ?? 0,
                        outputTokens: usage.candidatesTokenCount ?? 0
                    )
                }
                await handleSuccess(recordingId: recordingId, text: text)
            } catch {
                print("[Gemini Audio Parse Error]: \(error.localizedDescription)")
                await handleFailure(recordingId: recordingId, detail: "クラウド文字起こしの結果を取得できませんでした。もう一度試してください。")
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            backgroundCompletionHandler?()
            backgroundCompletionHandler = nil
        }
    }
}
