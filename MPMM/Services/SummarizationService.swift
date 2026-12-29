import Foundation
import CoreData
import UIKit

// MARK: - Gemini API 型定義

struct GeminiRequest: Encodable {
    struct Content: Encodable {
        struct Part: Encodable {
            let text: String
        }
        let parts: [Part]
    }
    let contents: [Content]
}

struct GeminiResponse: Decodable {
    struct Candidate: Decodable {
        struct Content: Decodable {
            struct Part: Decodable {
                let text: String
            }
            let parts: [Part]?
        }
        // 途中で止められた返事には、文章がないことがある。
        let content: Content?
        let finishReason: String?
    }
    struct UsageMetadata: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let thoughtsTokenCount: Int?

        // FR-10：思考トークンは candidatesTokenCount に含まれず、出力の単価で請求される。
        var billedOutputTokens: Int { (candidatesTokenCount ?? 0) + (thoughtsTokenCount ?? 0) }
    }
    let candidates: [Candidate]?  // 送った文章が断られた返事には、候補がない
    let usageMetadata: UsageMetadata?

    // 空の本文を「文字起こし済み」「要約済み」として保存しないよう、空文字はnilとして扱う（FR-05・FR-17）。
    var firstText: String? {
        let text = candidates?.first?.content?.parts?.first?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    // FR-05・FR-17：STOP以外の理由は後から増えることがあるため、名前を並べずに見分ける。
    var wasCutOff: Bool {
        guard let reason = candidates?.first?.finishReason else { return false }
        return reason != "STOP"
    }
}

// MARK: - エラー定義

enum SummarizationError: Error {
    case truncated
    case apiKeyMissing
    case emptyTranscription
    case quotaExhausted
    case httpError(Int)
    case parseFailed(Error)
    case networkError(Error)
}

// MARK: - サービス

@MainActor
class SummarizationService {
    static let shared = SummarizationService()
    private init() {}

    private let endpoint = "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent"
    private let chunkSize = 30_000

    // MARK: - 要約実行（FR-05）
    func summarize(recordingId: UUID, context: NSManagedObjectContext) async throws {
        guard let apiKey = KeychainService.load(key: "GeminiAPIKey"), !apiKey.isEmpty else {
            throw SummarizationError.apiKeyMissing
        }
        try await summarize(recordingId: recordingId, context: context) { try await self.callGemini(prompt: $0, apiKey: apiKey) }
    }

    func summarize(
        recordingId: UUID,
        context: NSManagedObjectContext,
        formats: SummaryFormatStore = .init(),
        progress: ProcessingProgressTracker? = nil,
        send: @MainActor (String) async throws -> String
    ) async throws {

        let transcriptionText: String = await context.perform {
            Transcription.fetch(for: recordingId, context: context)?.text ?? ""
        }
        guard !transcriptionText.isEmpty else {
            throw SummarizationError.emptyTranscription
        }

        // バックグラウンド実行猶予を確保する（画面ロック・軽い背景化への耐性。NF-06）
        // expirationHandlerは必ず指定し、猶予切れ時に自前でendBackgroundTaskを呼ぶ
        // （Apple公式ドキュメント：beginBackgroundTaskは呼んだら必ずendBackgroundTaskで対にする必要があり、
        // 怠るとwatchdogによってアプリごと強制終了される「バックグラウンドタスク不具合の最大要因」とされている。
        // TranscriptionService.swift の bgTask 実装と同じパターンに揃える。
        // このクラスを@MainActorにしたのは、この一貫したbgTask捕捉パターンをTranscriptionService.swiftと
        // 同様にSwift 6の並行性チェックに通すため（非MainActor関数内でvarをexpirationHandler・deferの
        // 両方から捕捉すると「reference to captured var in concurrently-executing code」となりビルドが通らない）
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "MPMM.summarization") {
            UIApplication.shared.endBackgroundTask(bgTask)
        }
        defer {
            UIApplication.shared.endBackgroundTask(bgTask)
        }

        await updateStatus(.summarizing, recordingId: recordingId, context: context)

        // FR-22：進み具合を画面に出す。
        let progress = progress ?? .shared
        progress.startSummary(recordingId, characters: transcriptionText.count, calls: callCount(for: transcriptionText))
        defer { progress.finishSummary(recordingId) }

        do {
            guard let summaryText = try await makeSummary(
                of: transcriptionText,
                format: formats.format(for: recordingId),
                recordingExists: { await context.perform { !Recording.wasDeleted(recordingId, in: context) } },
                send: {
                    let reply = try await send($0)
                    progress.finishSummaryCall(recordingId)
                    return reply
                }
            ) else { return }

            await context.perform {
                guard let recording = self.fetchRecording(recordingId, context: context) else { return }
                if let existing = Summary.fetch(for: recordingId, context: context) {
                    existing.text = summaryText
                    existing.createdAt = Date()
                } else {
                    let s = Summary(context: context)
                    s.id = UUID()
                    s.recordingId = recordingId
                    s.text = summaryText
                    s.createdAt = Date()
                }
                recording.status = RecordingStatus.summarized.rawValue
                recording.lastErrorDetail = nil
                try? context.save()
            }
        } catch let error as SummarizationError {
            await recordFailure(Self.detailMessage(for: error), recordingId: recordingId, context: context)
            throw error
        } catch {
            await recordFailure("ネットワーク接続を確認し、もう一度試してください。", recordingId: recordingId, context: context)
            throw SummarizationError.networkError(error)
        }
    }

    /// 要約のために送る回数。分けるときは、最後にまとめる1回が加わる。
    func callCount(for text: String) -> Int {
        text.count > chunkSize ? (text.count + chunkSize - 1) / chunkSize + 1 : 1
    }

    // 分けて送る途中で録音が削除されたら、残りを送らずnilを返す（FR-12）。
    func makeSummary(
        of text: String,
        format: SummaryFormat = .standard,
        recordingExists: @MainActor () async -> Bool,
        send: @MainActor (String) async throws -> String
    ) async throws -> String? {
        guard text.count > chunkSize else { return try await send(format.prompt(for: text)) }

        let chunks = stride(from: 0, to: text.count, by: chunkSize).map { offset -> String in
            let start = text.index(text.startIndex, offsetBy: offset)
            let end = text.index(start, offsetBy: min(chunkSize, text.count - offset))
            return String(text[start..<end])
        }
        var partialSummaries: [String] = []
        for chunk in chunks {
            guard await recordingExists() else { return nil }
            partialSummaries.append(try await send(format.prompt(for: chunk)))
        }
        guard await recordingExists() else { return nil }
        return try await send(format.mergePrompt(partialSummaries.joined(separator: "\n\n---\n\n")))
    }

    // コードレビュー🟡1対応：バックグラウンド経由（AutoSummarizeService等）で失敗した場合も
    // Recording.lastErrorDetailに詳細を残し、RecordingDetailViewのフォールバック表示で使えるようにする
    private static func detailMessage(for error: SummarizationError) -> String {
        switch error {
        case .apiKeyMissing: return "Gemini APIキーが未設定です。設定画面で入力してください。"
        case .httpError(let code): return "要約に失敗しました（エラーコード: \(code)）。もう一度試してください。"
        case .parseFailed: return "要約の取得に失敗しました。もう一度試してください。"
        case .truncated: return SummaryDetailError.truncated.message
        case .emptyTranscription: return "文字起こし結果がありません。先に文字起こしを実行してください。"
        case .quotaExhausted: return "APIのクレジットが不足しています。Google AI Studioで残高を確認してください。"
        case .networkError: return "ネットワーク接続を確認し、もう一度試してください。"
        }
    }

    // MARK: - Gemini API 呼び出し
    // sessionは、テストが本物の通信をしないためのもの。
    func callGemini(prompt: String, apiKey: String, session: URLSession = .shared) async throws -> String {
        guard let url = URL(string: endpoint) else {
            throw SummarizationError.httpError(0)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = GeminiRequest(contents: [.init(parts: [.init(text: prompt)])])
        request.httpBody = try? JSONEncoder().encode(body)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SummarizationError.networkError(error)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else {
            print("[Gemini API Error]: statusCode=\(statusCode)")
            if statusCode == 429 { throw SummarizationError.quotaExhausted }
            throw SummarizationError.httpError(statusCode)
        }

        do {
            let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
            // FR-10：結果が空でも、途中で切れても課金されるため、使用量は本文の確認より先に記録する。
            if let usage = decoded.usageMetadata {
                UsageTracker.shared.record(
                    inputTokens: usage.promptTokenCount ?? 0,
                    outputTokens: usage.billedOutputTokens
                )
            }
            guard !decoded.wasCutOff else { throw SummarizationError.truncated }
            guard let text = decoded.firstText else {
                throw SummarizationError.parseFailed(
                    NSError(domain: "Gemini", code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "candidates[0].content.parts[0].text が存在しない、または空"])
                )
            }
            return text
        } catch let error as SummarizationError {
            throw error
        } catch {
            print("[Gemini Parse Error]: statusCode=\(statusCode)")
            throw SummarizationError.parseFailed(error)
        }
    }

    // MARK: - ヘルパー
    // 作り直しの失敗では、今の要約をそのまま読めるよう「要約済み」に戻す。理由は残し、SCR-02で伝える（FR-05）。
    private func recordFailure(_ detail: String, recordingId: UUID, context: NSManagedObjectContext) async {
        let hasSummary = await context.perform { Summary.fetch(for: recordingId, context: context)?.text?.isEmpty == false }
        await updateStatus(hasSummary ? .summarized : .error, detail: detail, recordingId: recordingId, context: context)
    }

    // detailを指定した場合はRecording.lastErrorDetailに保存する（コードレビュー🟡1対応）。
    // 指定しない場合（既定値nil）はエラー以外の状態への遷移とみなし、前回のエラー詳細をクリアする
    private func updateStatus(_ status: RecordingStatus, detail: String? = nil, recordingId: UUID, context: NSManagedObjectContext) async {
        await context.perform {
            guard let recording = self.fetchRecording(recordingId, context: context) else { return }
            recording.status = status.rawValue
            recording.lastErrorDetail = detail
            try? context.save()
        }
    }

    private func fetchRecording(_ recordingId: UUID, context: NSManagedObjectContext) -> Recording? {
        let req = NSFetchRequest<Recording>(entityName: "Recording")
        req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
        req.fetchLimit = 1
        return try? context.fetch(req).first
    }
}
