import Foundation

// 画面に出す文章を組み立てる。保存されている文章は変えない。

// MARK: - 一覧の見出しと日時（FR-03）

enum RecordingDates {
    static func section(for date: Date, now: Date, calendar: Calendar = .japanese) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "今日" }
        if isYesterday(date, now: now, calendar: calendar) { return "昨日" }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return "今週" }
        if let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: now),
           calendar.isDate(date, equalTo: lastWeek, toGranularity: .weekOfYear) { return "先週" }
        return month.string(from: date)
    }

    static func isYesterday(_ date: Date, now: Date, calendar: Calendar = .japanese) -> Bool {
        calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } ?? false
    }

    static func day(_ date: Date) -> String { dayFormat.string(from: date) }
    static func time(_ date: Date) -> String { timeFormat.string(from: date) }

    private static let month = formatter("yyyy年M月")
    private static let dayFormat = formatter("M/d（E）")
    private static let timeFormat = formatter("H:mm")

    private static func formatter(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.calendar = .japanese
        formatter.dateFormat = pattern
        return formatter
    }
}

extension Calendar {
    // 端末の暦の設定によらず西暦・月曜始まりで数える。
    static let japanese: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "ja_JP")
        calendar.firstWeekday = 2
        return calendar
    }()
}

// MARK: - 表示名と検索（FR-03）

extension Recording {
    /// 名前を付けていない録音は、日時の羅列ではなく「10:15の録音」と出す。
    var displayTitle: String {
        let title = title ?? "", time = RecordingDates.time(createdAt ?? Date())
        if title.isEmpty || Self.matches(title, prefix: "") { return "\(time)の録音" }
        if Self.matches(title, prefix: "インポート ") { return "\(time)に取り込んだ音声" }
        return title
    }

    private static func matches(_ title: String, prefix: String) -> Bool {
        title.range(of: "^\(prefix)[0-9]{4}/[0-9]{2}/[0-9]{2} [0-9]{2}:[0-9]{2}$", options: .regularExpression) != nil
    }

    var isUntitled: Bool { displayTitle != title }

    func matchesName(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return [displayTitle, title ?? ""].contains { $0.range(of: query, options: options) != nil }
    }
}

// MARK: - 文字起こしの段落（FR-07）

enum TranscriptParagraphs {
    // 表示だけを分け、文字は足さない。保存・コピー・共有する文章は変えない。
    static func split(_ text: String, target: Int = 120) -> [String] {
        var paragraphs: [String] = [], current = ""
        func close() {
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { paragraphs.append(trimmed) }
            current = ""
        }
        var previous: Character = " "
        for character in text {
            if character == "\n" { close(); previous = character; continue }
            // 文の終わりの後の空白は、発言の切れ目とみなす。
            if character == " ", "。？！?!".contains(previous) { close(); previous = character; continue }
            current.append(character)
            // 切れ目のない長い文章は、文の終わりで分ける。句点がなければ読点・空白で分ける。
            if current.count >= target, "。？！?!".contains(character) { close() }
            else if current.count >= target * 2, "、 ".contains(character) { close() }
            previous = character
        }
        close()
        return paragraphs
    }
}

// MARK: - 要約を、Slackなどに貼っても読める文章にする（FR-09）

enum SummaryText {
    static func plain(_ markdown: String) -> String {
        var lines: [String] = [], header: [String]? = nil
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
            if line.hasPrefix("|") {
                let cells = line.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast()
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }
                guard header != nil else { header = cells; continue }
                if let text = row(cells) { lines.append("・" + text) }
                continue
            }
            header = nil
            if line.hasPrefix("## ") { lines.append("【\(line.dropFirst(3))】") }
            else if line.hasPrefix("#") { lines.append(line.drop { $0 == "#" || $0 == " " }.description) }
            else if line.hasPrefix("- ") { lines.append("・" + line.dropFirst(2)) }
            else { lines.append(line) }
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: "】\n\n", with: "】\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 「アクションアイテム」の節だけ。無い、または「なし」ならnil。
    static func actions(_ markdown: String) -> String? {
        guard let start = markdown.range(of: "## アクションアイテム") else { return nil }
        let rest = markdown[start.lowerBound...]
        let end = rest.dropFirst(3).range(of: "\n## ")?.lowerBound ?? rest.endIndex
        let text = plain(String(rest[..<end]))
        return text.components(separatedBy: "\n").contains { $0.hasPrefix("・") && !$0.hasPrefix("・なし") } ? text : nil
    }

    // 担当｜内容｜期限 → 担当：内容（期限）。空の欄は、記号ごと省く。
    private static func row(_ cells: [String]) -> String? {
        let filled = cells.filter { !$0.isEmpty && $0 != "-" }
        guard let first = filled.first, first != "なし" else { return nil }
        guard cells.count == 3 else { return filled.joined(separator: " / ") }
        let owner = cells[0].isEmpty || cells[0] == "-" ? "" : cells[0] + "："
        let due = cells[2].isEmpty || cells[2] == "-" ? "" : "（\(cells[2])）"
        return owner + cells[1] + due
    }
}

// MARK: - 失敗の案内（FR-07）

struct ErrorAdvice: Equatable {
    let message: String
    let code: Int?
    let needsSettings: Bool

    // 番号から分かる範囲で原因を伝える。分からないときは決めつけず、保存された文言を出す。
    init(detail: String) {
        let codeText = detail.range(of: "（エラーコード: [0-9]+）", options: .regularExpression)
        code = codeText.flatMap { Int(detail[$0].filter(\.isNumber)) }
        switch code {
        case 400, 401, 403:
            message = "Gemini APIキーが正しくないか、使えない状態の可能性があります。録音は残っています。"
        case 429:
            message = "Geminiの利用の上限に達したか、残高が足りない可能性があります。録音は残っています。"
        case .some(500...599):
            message = "Googleのサーバーが混み合っているようです。少し待ってから試してください。録音は残っています。"
        default:
            message = codeText.map { detail.replacingCharacters(in: $0, with: "") } ?? detail
        }
        needsSettings = [400, 401, 403].contains(code)
    }
}
