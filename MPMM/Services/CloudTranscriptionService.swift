import Foundation
import AVFoundation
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
    case fileTooLargeForInline  // 軽くしてもmaxInlineAudioBytesを超える
    case requestPreparationFailed

    // Recording.lastErrorDetailに保存する文言
    var detail: String {
        switch self {
        case .apiKeyMissing: return "Gemini APIキーが未設定です。設定画面で入力してください。"
        case .fileNotFound: return "音声ファイルが見つかりません。"
        case .fileTooLargeForInline: return "音声ファイルのサイズが上限を超えています。"
        case .requestPreparationFailed: return "リクエストの作成に失敗しました。"
        }
    }
}

@MainActor
final class CloudTranscriptionService: NSObject, ObservableObject {
    static let shared = CloudTranscriptionService()

    private let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent")!
    // Gemini APIの上限はリクエスト全体で100MB（公式ドキュメントで確認済み：2026-12-23）。
    // base64で4/3倍になるため、変換前の音声は74MBまでとする。
    nonisolated static let maxInlineAudioBytes = 74_000_000

    private let testConfiguration: URLSessionConfiguration?
    private let defaults: UserDefaults
    private let testContext: NSManagedObjectContext?
    private let progress: ProcessingProgressTracker
    private var minutesOnlyMarks: MinutesOnlyStore { MinutesOnlyStore(defaults: defaults) }

    private lazy var session: URLSession = {
        let config = testConfiguration
            ?? URLSessionConfiguration.background(withIdentifier: "com.hoshikenta.MPMM.cloudTranscription")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        // FR-17：応答データ・結果保存・イベント配信完了を同じ直列キューで処理する。
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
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

    // アプリではsharedだけを使う。引数は、テストが本物の通信・設定・保存先に触れないためのもの。
    init(testConfiguration: URLSessionConfiguration? = nil, defaults: UserDefaults = .standard,
         testContext: NSManagedObjectContext? = nil, progress: ProcessingProgressTracker? = nil) {
        self.testConfiguration = testConfiguration
        self.defaults = defaults
        self.testContext = testContext
        self.progress = progress ?? .shared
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
        guard let saved = defaults.dictionary(forKey: Self.pendingTasksDefaultsKey) as? [String: String] else { return }
        for (taskIdKey, recordingIdString) in saved {
            guard let taskId = Int(taskIdKey), let recordingId = UUID(uuidString: recordingIdString) else { continue }
            pendingTasks[taskId] = recordingId
        }
    }

    /// OSが送信を続けている録音のID。起動時の復旧（FR-15）で「中断された処理」と区別するために使う
    func activeRecordingIds() async -> Set<UUID> {
        reattachSession()
        let tasks = await session.allTasks
        return Set(tasks.compactMap { pendingTasks[$0.taskIdentifier] })
    }

    /// FR-22：裏にいる間と起動前に進んだ送信の量を読み直す。その間の通知は届かないことがあるため。
    func refreshUploadProgress() async {
        reattachSession()
        for task in await session.allTasks {
            guard let recordingId = pendingTasks[task.taskIdentifier] else { continue }
            progress.observeCloud(recordingId, sentBytes: task.countOfBytesSent, expectedBytes: task.countOfBytesExpectedToSend)
        }
    }

    private func persistPendingTasks() {
        let dict = Dictionary(uniqueKeysWithValues: pendingTasks.map { (String($0.key), $0.value.uuidString) })
        defaults.set(dict, forKey: Self.pendingTasksDefaultsKey)
    }

    // MARK: - 削除された録音の送信の取り消し（FR-12）
    // 送信はOSに預けてあり、録音を消しても止まらない。録音がもう無い送信を取り消す。
    // 送り終えた送信は止めない。音声は届いていて取り戻せず、使用量（FR-10）を記録できなくなるため。
    // 送信用ファイルと対応表の片付けは、取り消しでも呼ばれるdidCompleteWithErrorが行う。
    func cancelOrphanedUploads(context: NSManagedObjectContext) async {
        reattachSession()
        for task in await session.allTasks {
            guard let recordingId = pendingTasks[task.taskIdentifier],
                  !Self.isFullySent(sentBytes: task.countOfBytesSent, expectedBytes: task.countOfBytesExpectedToSend),
                  await context.perform({ Recording.wasDeleted(recordingId, in: context) }) else { continue }
            task.cancel()
        }
    }

    nonisolated static func isFullySent(sentBytes: Int64, expectedBytes: Int64) -> Bool {
        expectedBytes > 0 && sentBytes >= expectedBytes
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
    // FR-17：iOSはタスク作成時に本文をOS管理領域へコピーする。
    // ここでは1時間を過ぎたアプリ側の送信用ファイルだけを回収する。
    static func cleanupOrphanedPendingUploads() {
        let dir = pendingUploadsDirectory()
        let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(keys)
        ) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        for file in files {
            guard UUID(uuidString: file.lastPathComponent) != nil,
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let created = values.creationDate, created < cutoff else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - クラウド文字起こし開始（FR-17）
    static var hasAPIKey: Bool {
        KeychainService.load(key: "GeminiAPIKey")?.isEmpty == false
    }

    /// minutesOnlyなら、文字起こしを残さず、音声から議事録だけを作る（FR-23）。
    func transcribe(recordingId: UUID, context: NSManagedObjectContext, minutesOnly: Bool = false) async throws {
        guard let apiKey = KeychainService.load(key: "GeminiAPIKey"), !apiKey.isEmpty else {
            throw CloudTranscriptionError.apiKeyMissing
        }

        // NF-06：送信をOSに引き渡すまでの準備中に、画面ロック等で中断されないようにする。
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "MPMM.cloudUploadPreparation") {
            UIApplication.shared.endBackgroundTask(bgTask)
        }
        defer { UIApplication.shared.endBackgroundTask(bgTask) }

        // background URLSessionはHTTP bodyを直接持てないため、一時ファイルに書き出してuploadTask(with:fromFile:)を使う
        // tmpディレクトリではなく永続領域（PendingUploads）に置く（バックグラウンド中の消去を避けるため）
        guard let fileURL = try await prepareUpload(
            recordingId: recordingId, context: context, directory: Self.pendingUploadsDirectory(), minutesOnly: minutesOnly
        ) else { return }
        startUpload(of: fileURL, recordingId: recordingId, apiKey: apiKey)
    }

    func startUpload(of fileURL: URL, recordingId: UUID, apiKey: String) {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let task = session.uploadTask(with: request, fromFile: fileURL)
        pendingTasks[task.taskIdentifier] = recordingId
        receivedData[task.taskIdentifier] = Data()
        pendingFileURLs[task.taskIdentifier] = fileURL
        persistPendingTasks()
        task.resume()
    }

    // 送信用ファイルを作る。録音が存在しない場合と、準備中に削除された場合はnilを返す（FR-12）。
    // 途中で失敗した場合は必ずstatusを"error"にし、「文字起こし中」のまま残さない。
    func prepareUpload(
        recordingId: UUID, context: NSManagedObjectContext, directory: URL, minutesOnly: Bool = false,
        maxAudioBytes: Int = CloudTranscriptionService.maxInlineAudioBytes
    ) async throws -> URL? {
        guard let recording = await Self.fetchRecording(recordingId, context: context) else { return nil }
        let audioPath = recording.audioFilePath ?? ""
        let fileURL = directory.appendingPathComponent(UUID().uuidString)
        let format = minutesOnly ? SummaryFormatStore(defaults: defaults).format(for: recordingId) : nil
        minutesOnlyMarks.set(minutesOnly, for: recordingId)
        updateStatus(minutesOnly ? .summarizing : .transcribing, recordingId: recordingId, context: context)
        progress.startCloud(recordingId, durationSeconds: recording.duration, minutesOnly: minutesOnly)

        do {
            // 長い録音では音声とbase64の変換に時間がかかるため、メインスレッドの外で行う。
            try await Task.detached(priority: .userInitiated) {
                try Self.writeRequestBody(audioPath: audioPath, to: fileURL, minutesFormat: format, maxAudioBytes: maxAudioBytes)
            }.value
        } catch {
            let failure = error as? CloudTranscriptionError ?? .requestPreparationFailed
            progress.finishCloud(recordingId, succeeded: false)
            handleFailure(recordingId: recordingId, detail: failure.detail, context: context)
            throw failure
        }

        guard await Self.fetchRecording(recordingId, context: context) != nil else {
            try? FileManager.default.removeItem(at: fileURL)
            progress.finishCloud(recordingId, succeeded: false)
            return nil
        }
        return fileURL
    }

    nonisolated private static func writeRequestBody(
        audioPath: String, to fileURL: URL, minutesFormat: SummaryFormat?, maxAudioBytes: Int
    ) throws {
        // 途中でプロセスが終了しても起動時の掃除で回収されるよう、送信用ファイルと同じ場所にUUIDの名前で置く。
        let compactURL = fileURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: compactURL) }

        var uploadPath = audioPath
        if let size = fileSize(atPath: audioPath), size > maxAudioBytes {
            try writeCompactCopy(of: URL(fileURLWithPath: audioPath), to: compactURL)
            uploadPath = compactURL.path
            guard let compactSize = fileSize(atPath: uploadPath), compactSize <= maxAudioBytes else {
                throw CloudTranscriptionError.fileTooLargeForInline
            }
        }
        guard let audioData = FileManager.default.contents(atPath: uploadPath) else {
            throw CloudTranscriptionError.fileNotFound(uploadPath)
        }
        let prompt = minutesFormat?.audioPrompt
            ?? "この音声を一字一句正確に日本語で文字起こししてください。話者の発言以外の説明・注釈は含めないでください。"
        var body: [String: Any] = [
            "contents": [[
                "parts": [
                    ["text": prompt],
                    ["inline_data": ["mime_type": mimeType(of: audioData), "data": audioData.base64EncodedString()]]
                ]
            ]]
        ]
        // 文字起こしは推論不要なタスクのため、thinkingを最小にして出力トークンを抑える。
        // Gemini 3系は thinkingBudget ではなく thinkingLevel で指定する。議事録は、要約（FR-05）と同じく指定しない。
        if minutesFormat == nil {
            body["generationConfig"] = ["thinkingConfig": ["thinkingLevel": "MINIMAL"]]
        }
        // 「/」を「\/」に置き換えると、base64が約1.6%大きくなり上限の計算と合わなくなる。
        try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
            .write(to: fileURL, options: .atomic)
    }

    nonisolated private static func fileSize(atPath path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int
    }

    // 1チャンネル・16kHz・32kbpsのAACにしたコピーを作る。元のファイルは変更しない。
    // AVAudioFileは中身で形式を判定するため、拡張子が.m4aのWAV等（FR-21）も読める。
    nonisolated private static func writeCompactCopy(of source: URL, to destination: URL) throws {
        let output = try AVAudioFile(forWriting: destination, settings: [
            AVAudioFileTypeKey: kAudioFileM4AType,  // 拡張子のないファイル名でもm4aとして書き出す
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000
        ])
        let reader = try AudioChunkReader(url: source)
        guard let converter = AVAudioConverter(from: reader.format, to: output.processingFormat),
              let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 32_768) else {
            throw CloudTranscriptionError.requestPreparationFailed
        }
        converter.downmix = true

        var status = AVAudioConverterOutputStatus.haveData
        while status == .haveData {
            try autoreleasepool {
                var conversionError: NSError?
                status = converter.convert(to: buffer, error: &conversionError) { _, inputStatus in
                    reader.next(inputStatus)
                }
                if let error = reader.error ?? conversionError { throw error }
                if buffer.frameLength > 0 { try output.write(from: buffer) }
            }
        }
        guard status == .endOfStream else { throw CloudTranscriptionError.requestPreparationFailed }
    }

    // FR-21：共有で取り込んだ音声は中身がWAV等でも拡張子が.m4aになるため、先頭バイトで形式を判定する。
    nonisolated static func mimeType(of audio: Data) -> String {
        let head = [UInt8](audio.prefix(4))
        if head.starts(with: Array("RIFF".utf8)) { return "audio/wav" }
        if head.starts(with: Array("FORM".utf8)) { return "audio/aiff" }
        if head.starts(with: Array("ID3".utf8)) { return "audio/mp3" }
        if head.count >= 2, head[0] == 0xFF, head[1] & 0xE0 == 0xE0 {
            // 同期ワードに続くlayerが0ならADTS形式のAAC、それ以外はMP3。
            return head[1] & 0x06 == 0 ? "audio/aac" : "audio/mp3"
        }
        return "audio/mp4"
    }

    private static func fetchRecording(_ recordingId: UUID, context: NSManagedObjectContext) async -> Recording? {
        await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
            req.fetchLimit = 1
            return try? context.fetch(req).first
        }
    }

    // エラー以外の状態への遷移では、前回のエラー詳細を消す。
    private func updateStatus(_ status: RecordingStatus, recordingId: UUID, context: NSManagedObjectContext) {
        update(recordingId, context: context) {
            $0.status = status.rawValue
            $0.lastErrorDetail = nil
        }
    }

    private func update(_ recordingId: UUID, context: NSManagedObjectContext, _ change: (Recording) -> Void) {
        context.performAndWait {
            guard let recording = self.fetchRecordingSync(recordingId, context: context) else { return }
            change(recording)
            do {
                try context.save()
            } catch {
                print("[FR-17] Failed to save transcription status")
            }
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
    // バックグラウンド起動された処理中（.background/.inactive）の場合は連鎖せず、アプリが前面に戻ったときのFR-18に委ねる。
    // 理由：background URLSessionの転送完了イベントはアプリプロセスが再起動直後・短時間しか
    // 生存できない状態のことがあり、そこから複数回のGemini呼び出しを伴う要約を連鎖させるのはリスクが高い
    private func handleSuccess(recordingId: UUID, text: String, wasCutOff: Bool) {
        // 単一のcontextしか使わないアプリのため、シングルトンのcontextプロパティで
        // 呼び出し間を跨いで受け渡すのではなく、都度PersistenceController.sharedを直接参照する
        // （コードレビュー🟡2対応：複数コンテキストが同時に走った場合の設計上の罠を解消）
        let context = testContext ?? PersistenceController.shared.viewContext
        let saved = context.performAndWait {
            guard let recording = self.fetchRecordingSync(recordingId, context: context) else { return false }
            let existing = Transcription.fetch(for: recordingId, context: context)
            let partialTranscripts = PartialTranscriptStore(defaults: self.defaults)
            // やり直しも途中で切れたら、長い方を残す。手で直した文章は、短くても置き換えない。
            if wasCutOff, let existing, let current = existing.text, !current.isEmpty,
               existing.isEdited || text.count <= current.count {
                recording.failTranscription("やり直しも途中で切れました。オンデバイスも選べます。", in: context)
                do { try context.save() } catch { print("[FR-17] Failed to save transcription status") }
                return false
            }
            if let existing {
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
            // 印は保存の前に付け、保存できてから消す。途中で失敗しても、欠けた文章が完成品に見えないようにする。
            if wasCutOff { partialTranscripts.set(true, for: recordingId) }
            do {
                try context.save()
                if !wasCutOff { partialTranscripts.set(false, for: recordingId) }
                return true
            } catch {
                print("[FR-17] Failed to save transcription result")
                return false
            }
        }

        guard saved else { return }
        // 前面にあるか・自動要約が有効かは呼び出し先で確かめる。二重の要約を防ぐため、直接SummarizationServiceを呼ばない。
        Task {
            await AutoSummarizeService.summarizePendingTranscriptions(context: context)
        }
    }

    // 議事録だけの結果（FR-23）。文字起こしとしては保存しない。
    private func handleMinutes(recordingId: UUID, text: String) {
        let context = testContext ?? PersistenceController.shared.viewContext
        update(recordingId, context: context) { $0.finishSummary(text, in: context) }
    }

    private func handleFailure(recordingId: UUID, detail: String, context: NSManagedObjectContext? = nil) {
        let context = context ?? testContext ?? PersistenceController.shared.viewContext
        let isMinutes = minutesOnlyMarks.contains(recordingId)
        update(recordingId, context: context) {
            if isMinutes { $0.failSummary(detail, in: context) } else { $0.failTranscription(detail, in: context) }
        }
    }
}

// 長い録音を一度にメモリへ載せず、AVAudioConverterへ少しずつ渡す（FR-17）。
// convertの呼び出し中に、同じスレッドからだけ使われる。
private final class AudioChunkReader: @unchecked Sendable {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    private(set) var error: Error?
    var format: AVAudioFormat { file.processingFormat }

    init(url: URL) throws {
        file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768) else {
            throw CloudTranscriptionError.requestPreparationFailed
        }
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        do {
            if file.framePosition < file.length {
                try file.read(into: buffer)
                if buffer.frameLength > 0 {
                    status.pointee = .haveData
                    return buffer
                }
            }
        } catch {
            self.error = error
        }
        status.pointee = .endOfStream
        return nil
    }
}

// MARK: - URLSessionDataDelegate / URLSessionTaskDelegate

extension CloudTranscriptionService: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated {
            receivedData[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        MainActor.assumeIsolated {
            guard let recordingId = pendingTasks[task.taskIdentifier] else { return }
            progress.observeCloud(recordingId, sentBytes: totalBytesSent, expectedBytes: totalBytesExpectedToSend)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            let taskId = task.taskIdentifier
            guard let recordingId = pendingTasks[taskId] else { return }
            let isMinutes = minutesOnlyMarks.contains(recordingId)
            let work = isMinutes ? "要約" : "クラウド文字起こし"
            var isComplete = false
            defer {
                progress.finishCloud(recordingId, succeeded: isComplete)
                pendingTasks[taskId] = nil
                receivedData[taskId] = nil
                if let fileURL = pendingFileURLs[taskId] {
                    try? FileManager.default.removeItem(at: fileURL)
                    pendingFileURLs[taskId] = nil
                }
                persistPendingTasks()
            }

            let statusCode = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            if error != nil {
                print("[Gemini Audio Error]: statusCode=\(statusCode)")
                handleFailure(recordingId: recordingId, detail: "\(work)に失敗しました。もう一度試してください。")
                return
            }
            guard statusCode == 200, let data = receivedData[taskId] else {
                print("[Gemini Audio Error]: statusCode=\(statusCode)")
                handleFailure(recordingId: recordingId, detail: "\(work)に失敗しました（エラーコード: \(statusCode)）。もう一度試してください。")
                return
            }
            do {
                let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
                // FR-10：結果が空でも課金されるため、使用量は本文の確認より先に記録する。
                if let usage = decoded.usageMetadata {
                    UsageTracker.shared.record(
                        inputTokens: usage.promptTokenCount ?? 0,
                        outputTokens: usage.billedOutputTokens
                    )
                }
                guard let text = decoded.firstText else {
                    handleFailure(recordingId: recordingId, detail: "\(work)の結果を取得できませんでした。もう一度試してください。")
                    return
                }
                isComplete = !decoded.wasCutOff
                if !isMinutes {
                    handleSuccess(recordingId: recordingId, text: text, wasCutOff: decoded.wasCutOff)
                } else if isComplete {
                    handleMinutes(recordingId: recordingId, text: text)
                } else {
                    // 途中までの議事録は、完成品に見えるため保存しない（FR-05 エラー⑥と同じ）。
                    handleFailure(recordingId: recordingId, detail: SummaryDetailError.truncated.message)
                }
            } catch {
                print("[Gemini Audio Parse Error]: statusCode=\(statusCode)")
                handleFailure(recordingId: recordingId, detail: "\(work)の結果を取得できませんでした。もう一度試してください。")
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            let completionHandler = backgroundCompletionHandler
            backgroundCompletionHandler = nil
            completionHandler?()
        }
    }
}
