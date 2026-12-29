import Foundation
import CoreData

// MARK: - 要約の形式（FR-05）

enum SummaryFormat: String, CaseIterable, Identifiable {
    case standard, brief, detailed

    var id: Self { self }

    var name: String {
        switch self {
        case .standard: return "標準"
        case .brief: return "要点だけ"
        case .detailed: return "詳しい記録"
        }
    }

    var explanation: String {
        switch self {
        case .standard: return "内容に合わせて、会議・講演などの形でまとめる"
        case .brief: return "3行の概要と、決定事項・アクション"
        case .detailed: return "議題ごとの経緯と発言、決定の理由、宿題"
        }
    }

    // MARK: - Geminiへの指示文

    func prompt(for text: String) -> String {
        guard let template else { return Self.standardPrompt(text) }
        return """
        以下は音声の文字起こしテキストです。内容を分析し、指定した形式でまとめてください。

        【重要】文字起こしは自動生成のため、誤変換・不自然な語句・意味の通らない表現が含まれる場合があります。
        前後の文脈・話の流れから正しい意味を推測し、内容が成立するよう補完した上でまとめてください。

        【形式】内容の種類にかかわらず、必ず次の見出しと順番でまとめてください。見出しを足したり省いたりしないでください。

        \(template)

        ---
        【文字起こしテキスト】
        \(text)
        """
    }

    /// 音声から直接まとめる（FR-23）。見出しは、文字起こしから作るときと同じにする。
    var audioPrompt: String {
        let form = template.map {
            """
            【形式】内容の種類にかかわらず、必ず次の見出しと順番でまとめてください。見出しを足したり省いたりしないでください。

            \($0.replacingOccurrences(of: "文字起こしの中で", with: "話の中で"))
            """
        } ?? Self.standardRules
        return """
        添付した音声を聞いて内容を分析し、適切な形式でまとめてください。発言をそのまま書き起こした文章は付けず、まとめだけを書いてください。

        【重要】聞き取りにくい箇所は、前後の文脈・話の流れから正しい意味を推測してください。話に出ていないことは書かないでください。

        \(form)
        """
    }

    // 長い文字起こしを分けて要約した後、1つにまとめる。
    func mergePrompt(_ summaries: String) -> String {
        guard let template else { return Self.standardMergePrompt(summaries) }
        return """
        以下の複数の部分要約を1つにまとめてください。
        【重要】文字起こし由来の誤変換・不自然な表現は文脈から補完して成立する内容にしてください。

        【形式】必ず次の見出しと順番でまとめてください。見出しを足したり省いたりしないでください。

        \(template)

        ---
        【部分要約】
        \(summaries)
        """
    }

    // 「標準」は内容の種類を見分けるため、決まった見出しを持たない。
    private var template: String? {
        switch self {
        case .standard:
            return nil
        case .brief:
            return """
            # 議事録

            ## 概要（3行以内）
            目的・結論を簡潔にまとめる。

            ## 決定事項
            - 決定1（なければ「なし」と記載）

            \(Self.actionItems)
            """
        case .detailed:
            return """
            # 議事録

            ## 概要（3行以内）
            目的・結論を簡潔にまとめる。

            ## 議題ごとの記録
            ### 議題の名前
            - 経緯：話がどう進んだか
            - 主な発言：判断に影響した発言・意見の要点
            （議題の数だけ繰り返す。発言した人の名前は、文字起こしの中で分かるときだけ書き、推測で書かない）

            ## 決定事項
            - 決定1（理由：そう決めた理由。話に出ていなければ理由は書かない）
            （なければ「なし」と記載）

            ## 保留・宿題
            - 決まらなかったこと・次までに確かめること（なければ「なし」と記載）

            \(Self.actionItems)
            """
        }
    }

    // 「アクションだけコピー」（FR-09）が読めるよう、「標準」と同じ見出しと表にする。
    private static let actionItems = """
        ## アクションアイテム
        | 担当 | 内容 | 期限 |
        |---|---|---|
        （なければ「なし」と記載）
        """

    private static func standardPrompt(_ text: String) -> String {
        """
        以下は音声の文字起こしテキストです。内容を分析し、適切な形式でまとめてください。

        【重要】文字起こしは自動生成のため、誤変換・不自然な語句・意味の通らない表現が含まれる場合があります。
        前後の文脈・話の流れから正しい意味を推測し、内容が成立するよう補完した上でまとめてください。

        \(standardRules)

        ---
        【文字起こしテキスト】
        \(text)
        """
    }

    private static let standardRules = """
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
        """

    private static func standardMergePrompt(_ summaries: String) -> String {
        """
        以下の複数の部分要約を1つにまとめてください。
        元の内容の種類（会議・作業説明・講演・インタビュー・ブレスト・一般メモ）に合わせた形式を維持してください。
        【重要】文字起こし由来の誤変換・不自然な表現は文脈から補完して成立する内容にしてください。

        \(summaries)
        """
    }
}

// MARK: - 録音ごとに選んだ形式の記憶（FR-05）
//
// 要約は後から裏で始まることがある（FR-18）ため、次の録音で別の形式を選んでも変わらないよう録音ごとに覚える。

struct SummaryFormatStore {
    private static let lastKey = "lastSummaryFormat"
    private static let formatsKey = "summaryFormats"
    var defaults = UserDefaults.standard

    private var formats: [String: String] {
        defaults.dictionary(forKey: Self.formatsKey) as? [String: String] ?? [:]
    }

    /// 選んでいない録音は、前回選んだ形式にする。
    func format(for recordingId: UUID?) -> SummaryFormat {
        let saved = recordingId.flatMap { formats[$0.uuidString] } ?? defaults.string(forKey: Self.lastKey)
        return saved.flatMap(SummaryFormat.init) ?? .standard
    }

    func choose(_ format: SummaryFormat, for recordingId: UUID) {
        defaults.set(formats.merging([recordingId.uuidString: format.rawValue]) { $1 }, forKey: Self.formatsKey)
        defaults.set(format.rawValue, forKey: Self.lastKey)
    }

    // 録音を読み取れなかったときは、残っている録音の分まで消さないよう何もしない。
    func removeDeletedRecordings(context: NSManagedObjectContext) {
        guard !formats.isEmpty,
              let recordings = try? context.fetch(NSFetchRequest<Recording>(entityName: "Recording")) else { return }
        let ids = Set(recordings.compactMap { $0.id?.uuidString })
        defaults.set(formats.filter { ids.contains($0.key) }, forKey: Self.formatsKey)
    }
}
