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
            let parts: [Part]
        }
        let content: Content
    }
    struct UsageMetadata: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let thoughtsTokenCount: Int?

        // FR-10：思考トークンは candidatesTokenCount に含まれず、出力の単価で請求される。
        var billedOutputTokens: Int { (candidatesTokenCount ?? 0) + (thoughtsTokenCount ?? 0) }
    }
    let candidates: [Candidate]
    let usageMetadata: UsageMetadata?

    // 空の本文を「文字起こし済み」「要約済み」として保存しないよう、空文字はnilとして扱う（FR-05・FR-17）。
    var firstText: String? {
        let text = candidates.first?.content.parts.first?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }
}

// MARK: - エラー定義

enum SummarizationError: Error {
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

        do {
            guard let summaryText = try await makeSummary(
                of: transcriptionText,
                recordingExists: { await context.perform { !Recording.wasDeleted(recordingId, in: context) } },
                send: { try await self.callGemini(prompt: $0, apiKey: apiKey) }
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
            await updateStatus(.error, detail: Self.detailMessage(for: error), recordingId: recordingId, context: context)
            throw error
        } catch {
            await updateStatus(.error, detail: "ネットワーク接続を確認し、もう一度試してください。", recordingId: recordingId, context: context)
            throw SummarizationError.networkError(error)
        }
    }

    // 分けて送る途中で録音が削除されたら、残りを送らずnilを返す（FR-12）。
    func makeSummary(
        of text: String,
        recordingExists: @MainActor () async -> Bool,
        send: @MainActor (String) async throws -> String
    ) async throws -> String? {
        guard text.count > chunkSize else { return try await send(makePrompt(text)) }

        let chunks = stride(from: 0, to: text.count, by: chunkSize).map { offset -> String in
            let start = text.index(text.startIndex, offsetBy: offset)
            let end = text.index(start, offsetBy: min(chunkSize, text.count - offset))
            return String(text[start..<end])
        }
        var partialSummaries: [String] = []
        for chunk in chunks {
            guard await recordingExists() else { return nil }
            partialSummaries.append(try await send(makePrompt(chunk)))
        }
        guard await recordingExists() else { return nil }
        return try await send(makeMergePrompt(partialSummaries.joined(separator: "\n\n---\n\n")))
    }

    // コードレビュー🟡1対応：バックグラウンド経由（AutoSummarizeService等）で失敗した場合も
    // Recording.lastErrorDetailに詳細を残し、RecordingDetailViewのフォールバック表示で使えるようにする
    private static func detailMessage(for error: SummarizationError) -> String {
        switch error {
        case .apiKeyMissing: return "Gemini APIキーが未設定です。設定画面で入力してください。"
        case .httpError(let code): return "要約に失敗しました（エラーコード: \(code)）。もう一度試してください。"
        case .parseFailed: return "要約の取得に失敗しました。もう一度試してください。"
        case .emptyTranscription: return "文字起こし結果がありません。先に文字起こしを実行してください。"
        case .quotaExhausted: return "APIのクレジットが不足しています。Google AI Studioで残高を確認してください。"
        case .networkError: return "ネットワーク接続を確認し、もう一度試してください。"
        }
    }

    // MARK: - Gemini API 呼び出し
    private func callGemini(prompt: String, apiKey: String) async throws -> String {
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
            (data, response) = try await URLSession.shared.data(for: request)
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
            // FR-10：結果が空でも課金されるため、使用量は本文の確認より先に記録する。
            if let usage = decoded.usageMetadata {
                UsageTracker.shared.record(
                    inputTokens: usage.promptTokenCount ?? 0,
                    outputTokens: usage.billedOutputTokens
                )
            }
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

    // MARK: - プロンプト
    private func makePrompt(_ text: String) -> String {
        """
        以下は音声の文字起こしテキストです。内容を分析し、適切な形式でまとめてください。

        【重要】文字起こしは自動生成のため、誤変換・不自然な語句・意味の通らない表現が含まれる場合があります。
        前後の文脈・話の流れから正しい意味を推測し、内容が成立するよう補完した上でまとめてください。

        【判定ルール】以下の6種類から最も適切なものを1つ選んでまとめてください。
        - 複数人の議論・質疑応答・意思決定が含まれる → 「会議・ミーティング」
        - 手順・操作・やり方の説明が中心 → 「作業説明」
        - 1人が聴衆に向けて教育的・情報的な内容を話している → 「講演・セミナー」
        - 2者間の質問と回答のやり取りが中心 → 「インタビュー」
        - アイデア出しや発散的な議論（決定事項がほぼない） → 「ブレスト」
        - どれにも当てはまらない、または判断できない → 「一般メモ」

        ---

        【会議・ミーティングの場合】
        # 議事録

        ## 概要（3行以内）
        ミーティングの目的・結論を簡潔にまとめる。

        ## 議題・討議内容
        - 議題1：内容の要点

        ## 決定事項
        - 決定1（なければ「なし」と記載）

        ## アクションアイテム
        | 担当 | 内容 | 期限 |
        |---|---|---|
        （なければ「なし」と記載）

        ---

        【作業説明の場合】
        # 作業まとめ

        ## 概要（3行以内）
        作業の目的・対象を簡潔に説明する。

        ## 手順
        1. ステップ1
        2. ステップ2

        ## ポイント・注意事項
        - 注意点1（なければ「なし」と記載）

        ## 確認事項
        - 確認項目1（なければ「なし」と記載）

        ---

        【講演・セミナーの場合】
        # 講演まとめ

        ## 概要（3行以内）
        講演のテーマ・目的・結論を簡潔にまとめる。

        ## 主要ポイント
        - ポイント1
        - ポイント2

        ## キーワード・用語
        - 用語1：説明（なければ「なし」と記載）

        ## 学び・気づき
        - 気づき1（なければ「なし」と記載）

        ---

        【インタビューの場合】
        # インタビューまとめ

        ## 概要（3行以内）
        インタビューのテーマ・対象を簡潔にまとめる。

        ## Q&A
        **Q：質問内容**
        A：回答内容
        （主要なやり取りを列挙する）

        ## キーポイント
        - 重要な発言・回答（なければ「なし」と記載）

        ---

        【ブレストの場合】
        # ブレストまとめ

        ## テーマ
        ブレストのテーマ・目的を1行で記載する。

        ## 出たアイデア
        - アイデア1
        - アイデア2

        ## 有望なアイデア・次のステップ
        - アイデム（なければ「なし」と記載）

        ## キーワード
        - キーワード1（なければ「なし」と記載）

        ---

        【一般メモの場合】
        # メモまとめ

        ## 概要（3行以内）
        内容のテーマ・目的を簡潔にまとめる。

        ## 主な内容
        - ポイント1
        - ポイント2

        ## 補足・気になる点
        - 補足事項（なければ「なし」と記載）

        ---
        【文字起こしテキスト】
        \(text)
        """
    }

    private func makeMergePrompt(_ summaries: String) -> String {
        """
        以下の複数の部分要約を1つにまとめてください。
        元の内容の種類（会議・作業説明・講演・インタビュー・ブレスト・一般メモ）に合わせた形式を維持してください。
        【重要】文字起こし由来の誤変換・不自然な表現は文脈から補完して成立する内容にしてください。

        \(summaries)
        """
    }

    // MARK: - ヘルパー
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
