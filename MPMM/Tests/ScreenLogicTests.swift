import XCTest
import CoreData
import AVFoundation
@testable import MPMM

// 画面に出す文章と、操作の判断を確かめる。マイク・通信は使わない。

final class DisplayTextTests: XCTestCase {
    private var persistence: PersistenceController!
    private var context: NSManagedObjectContext { persistence.viewContext }

    override func setUp() { persistence = PersistenceController(inMemory: true) }
    override func tearDown() { persistence = nil }

    // 端末の時間帯・暦によらず同じ結果になるよう、判定と同じ暦で日時を作る。
    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(Calendar.japanese.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func recording(_ title: String?, _ createdAt: Date) -> Recording {
        let recording = Recording(context: context)
        recording.id = UUID()
        recording.title = title
        recording.createdAt = createdAt
        return recording
    }

    // MARK: - FR-03：日付の見出し

    func testSection_groupsByDayWeekAndMonth() throws {
        let friday = try date(2026, 12, 25, 10)
        let cases: [(Date, String)] = [
            (try date(2026, 12, 25, 0, 1), "今日"),
            (try date(2026, 12, 24, 23, 59), "昨日"),
            (try date(2026, 12, 21), "今週"),
            (try date(2026, 12, 20), "先週"),
            (try date(2026, 12, 14), "先週"),
            (try date(2026, 12, 13), "2026年12月"),
            (try date(2025, 12, 25), "2025年12月")
        ]
        for (day, expected) in cases {
            XCTAssertEqual(RecordingDates.section(for: day, now: friday), expected, "\(day)")
        }
    }

    func testSection_acrossWeekAndYear() throws {
        // 月曜から見た日曜は、週が違っても「昨日」。
        XCTAssertEqual(RecordingDates.section(for: try date(2026, 12, 20), now: try date(2026, 12, 21)), "昨日")
        // 年をまたいでも、同じ週なら「今週」。
        XCTAssertEqual(RecordingDates.section(for: try date(2026, 12, 30), now: try date(2027, 1, 1)), "今週")
    }

    // MARK: - FR-03：表示名と検索

    func testDisplayTitle_shortensUnnamedRecordings() throws {
        let createdAt = try date(2026, 12, 25, 10, 15)
        XCTAssertEqual(recording("2026/12/25 10:15", createdAt).displayTitle, "10:15の録音")
        XCTAssertEqual(recording(nil, createdAt).displayTitle, "10:15の録音")
        XCTAssertEqual(recording("インポート 2026/12/25 10:15", createdAt).displayTitle, "10:15に取り込んだ音声")
        XCTAssertEqual(recording("営業定例", createdAt).displayTitle, "営業定例")
        // 日時が含まれるだけの名前は、付けた名前として扱う。
        XCTAssertEqual(recording("定例 2026/12/25 10:15", createdAt).displayTitle, "定例 2026/12/25 10:15")
    }

    func testFormattedDuration_isNotMistakenForClockTime() {
        // 時刻（20:34）と並べるため、「:」を使わず単位を付ける。
        let recording = Recording(context: context)
        for (seconds, expected) in [(0.0, "0秒"), (10.9, "10秒"), (60, "1分"), (754, "12分34秒"), (3600, "1時間"), (3725, "1時間2分")] {
            recording.duration = seconds
            XCTAssertEqual(recording.formattedDuration, expected)
        }
    }

    func testDefaultTitle_isTreatedAsUnnamed() throws {
        // 録音を始めたときに付く題名の形が変わったら、ここで気づけるようにする。
        let createdAt = try date(2026, 12, 25, 10, 15)
        XCTAssertTrue(recording(DateFormatter.recordingTimestamp.string(from: createdAt), createdAt).isUntitled)
    }

    func testMatchesName() throws {
        let createdAt = try date(2026, 12, 25, 10, 15)
        let named = recording("山田さん 1on1", createdAt)
        for query in ["", "  ", "山田", "1ON1", "１on１", " 1on1 "] { XCTAssertTrue(named.matchesName(query), query) }
        XCTAssertFalse(named.matchesName("田中"))
        let unnamed = recording("2026/12/25 10:15", createdAt)
        XCTAssertTrue(unnamed.matchesName("10:15の録音"))
        XCTAssertTrue(unnamed.matchesName("2026/12/25"))
    }

    // MARK: - FR-07：段落

    func testParagraphs_splitAtSentencesWithoutChangingText() {
        XCTAssertEqual(TranscriptParagraphs.split("始めます。 次です。\nおわり"), ["始めます。", "次です。", "おわり"])
        XCTAssertEqual(TranscriptParagraphs.split("  \n\n "), [])

        for text in [String(repeating: "これは長い話です。", count: 60), String(repeating: "句点がない話、", count: 100)] {
            let paragraphs = TranscriptParagraphs.split(text)
            XCTAssertGreaterThan(paragraphs.count, 1)
            XCTAssertEqual(paragraphs.joined(), text)
        }
    }

    func testParagraphs_doNotBreakInsideSentences() {
        XCTAssertEqual(TranscriptParagraphs.split("Yahoo! ニュースを見ました。 次です。"), ["Yahoo! ニュースを見ました。", "次です。"])
        XCTAssertEqual(TranscriptParagraphs.split("本当ですか? はい。"), ["本当ですか?", "はい。"])
        // 長い文章でも、閉じ括弧や続きの記号を次の段落に送らない。
        let quoted = String(repeating: "あ", count: 119) + "。」と言いました。" + String(repeating: "い", count: 119) + "!?次です。"
        let paragraphs = TranscriptParagraphs.split(quoted)
        XCTAssertEqual(paragraphs.joined(), quoted)
        XCTAssertFalse(paragraphs.contains { "」?".contains($0.first ?? " ") }, "\(paragraphs)")
    }

    func testParagraphs_longTextWithoutAnyBreakIsStillSplitQuickly() {
        let text = String(repeating: "あ", count: 30_000), start = Date()
        let paragraphs = TranscriptParagraphs.split(text)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertGreaterThan(paragraphs.count, 1)
        XCTAssertEqual(paragraphs.joined(), text)
    }

    // MARK: - FR-09：コピーの形

    func testSummaryActions_keepWorkWithoutOwnerOrClosingBar() {
        // 担当が決まっていない作業も、行末の「|」を省いた行も、内容を落とさない。
        let text = "## アクションアイテム\n| 担当 | 内容 | 期限 |\n|---|---|---|\n| なし | 会議室の予約 | 来週 |\n| 山田 | 計画の提出 | 来週金曜\n| 田中 | 予算案 | なし |"
        XCTAssertEqual(SummaryText.actions(text), "【アクションアイテム】\n・会議室の予約（来週）\n・山田：計画の提出（来週金曜）\n・田中：予算案")
    }

    private let minutes = """
    # 議事録

    ## 決定事項
    - **A案**で進める

    ## アクションアイテム
    | 担当 | 内容 | 期限 |
    |---|---|---|
    | 山田 | 計画の提出 | 来週金曜 |
    | - | 会議室の予約 | |

    ## 補足
    - なし
    """

    func testPlainSummary_readsWithoutMarkdown() {
        XCTAssertEqual(SummaryText.plain(minutes), """
        議事録

        【決定事項】
        ・A案で進める

        【アクションアイテム】
        ・山田：計画の提出（来週金曜）
        ・会議室の予約

        【補足】
        ・なし
        """)
    }

    func testSummaryActions_onlyWhenThereAreActions() {
        XCTAssertEqual(SummaryText.actions(minutes), "【アクションアイテム】\n・山田：計画の提出（来週金曜）\n・会議室の予約")
        XCTAssertNil(SummaryText.actions("## 決定事項\n- A"))
        XCTAssertNil(SummaryText.actions("## アクションアイテム\n- なし"))
        XCTAssertNil(SummaryText.actions("## アクションアイテム\n| 担当 | 内容 | 期限 |\n|---|---|---|\n| なし | なし | なし |"))
    }

    // MARK: - FR-07：エラーの案内

    func testErrorAdvice_explainsKnownCodes() {
        let key = ErrorAdvice(detail: "要約に失敗しました（エラーコード: 403）。もう一度試してください。")
        XCTAssertEqual(key.code, 403)
        XCTAssertTrue(key.needsSettings)
        XCTAssertTrue(key.message.contains("APIキー"))

        let busy = ErrorAdvice(detail: "クラウド文字起こしに失敗しました（エラーコード: 503）。もう一度試してください。")
        XCTAssertEqual(busy.code, 503)
        XCTAssertFalse(busy.needsSettings)
        XCTAssertTrue(busy.message.contains("混み合っている"))

        XCTAssertTrue(ErrorAdvice(detail: "失敗しました（エラーコード: 429）。").message.contains("上限"))
    }

    func testErrorAdvice_pointsToBalanceWhenCreditMayBeGone() {
        // 残高が0になるとGeminiは402を返す。上限（429）と、要約の「クレジット不足」でも残高を確かめられるようにする。
        let empty = ErrorAdvice(detail: "クラウド文字起こしに失敗しました（エラーコード: 402）。もう一度試してください。")
        XCTAssertEqual(empty.code, 402)
        XCTAssertEqual(empty.message, "Geminiの残高がなくなった可能性があります。残高を足してから試してください。録音は残っています。")
        XCTAssertTrue(empty.needsBalance)
        XCTAssertFalse(empty.needsSettings)

        XCTAssertTrue(ErrorAdvice(detail: "失敗しました（エラーコード: 429）。").needsBalance)
        XCTAssertTrue(ErrorAdvice(detail: SummaryDetailError.quotaExhausted.message).needsBalance)
        for code in [403, 404, 503] { XCTAssertFalse(ErrorAdvice(detail: "失敗しました（エラーコード: \(code)）。").needsBalance) }
        XCTAssertFalse(ErrorAdvice(detail: "ネットワーク接続を確認し、もう一度試してください。").needsBalance)
    }

    func testErrorAdvice_keepsSavedMessageWhenCauseIsUnknown() {
        let unknown = ErrorAdvice(detail: "要約に失敗しました（エラーコード: 404）。もう一度試してください。")
        XCTAssertEqual(unknown.code, 404)
        XCTAssertEqual(unknown.message, "要約に失敗しました。もう一度試してください。")

        let offline = ErrorAdvice(detail: "ネットワーク接続を確認し、もう一度試してください。")
        XCTAssertNil(offline.code)
        XCTAssertEqual(offline.message, "ネットワーク接続を確認し、もう一度試してください。")
    }

    func testPartialTranscriptText_saysWhatRemains() {
        // FR-07・FR-17
        let notice = PartialTranscriptText.message(failure: nil, hasSummary: false)
        XCTAssertEqual(notice, "Geminiの返事が途中で切れたため、続きがありません。やり直すと、今の文章は置き換わります。")
        XCTAssertEqual(PartialTranscriptText.message(failure: nil, hasSummary: true),
                       notice + "要約は、やり直した後に「…」から作り直してください。")
        XCTAssertEqual(
            PartialTranscriptText.message(failure: "クラウド文字起こしに失敗しました（エラーコード: 503）。もう一度試してください。", hasSummary: true),
            "やり直せませんでした。Googleのサーバーが混み合っているようです。少し待ってから試してください。今の文章は残っています。"
        )
    }

    // MARK: - FR-08：編集

    func testTranscriptDraft_asksOnlyWhenChanged() {
        var draft = TranscriptDraft("始めます。 次です。")
        XCTAssertEqual(draft.text, "始めます。\n\n次です。")
        XCTAssertFalse(draft.hasChanges)
        XCTAssertFalse(draft.canSave)

        draft.text = "始めます。\n\n次の議題です。"
        XCTAssertTrue(draft.hasChanges)
        XCTAssertTrue(draft.canSave)

        draft.text = " \n "
        XCTAssertTrue(draft.hasChanges)
        XCTAssertFalse(draft.canSave)
    }

    // MARK: - FR-06：再生位置

    func testPlaybackSkip_staysWithinAudio() {
        XCTAssertEqual(PlaybackViewModel.position(after: 15, from: 30, duration: 100), 0.45, accuracy: 0.001)
        XCTAssertEqual(PlaybackViewModel.position(after: -15, from: 5, duration: 100), 0)
        XCTAssertEqual(PlaybackViewModel.position(after: 15, from: 95, duration: 100), 1)
        XCTAssertEqual(PlaybackViewModel.position(after: 15, from: 0, duration: 0), 0)
        XCTAssertEqual(PlaybackViewModel.format(754), "12:34")
        XCTAssertEqual(PlaybackViewModel.format(3725), "01:02:05")
    }
}

// MARK: - 録音中と停止直後

private final class LevelRecorderService: AudioRecorderService {
    var level: Float = 0
    override func currentAveragePower() -> Float { level }
}

@MainActor
final class RecordingScreenTests: XCTestCase {
    private var persistence: PersistenceController!
    private var context: NSManagedObjectContext { persistence.viewContext }

    override func setUp() async throws { persistence = PersistenceController(inMemory: true) }
    override func tearDown() async throws { persistence = nil }

    func testWaveform_followsRealLevelAndStopsWhilePaused() {
        // FR-01・FR-13
        let service = LevelRecorderService()
        let viewModel = RecordingViewModel(recorderService: service)
        viewModel.isRecording = true

        service.level = 1
        viewModel.appendLevel()
        service.level = 0.625
        viewModel.appendLevel()
        XCTAssertEqual(viewModel.waveformLevels.count, RecordingViewModel.levelCount)
        XCTAssertEqual(Array(viewModel.waveformLevels.suffix(3)), [0, 1, 0.5])

        viewModel.isPaused = true
        viewModel.appendLevel()
        XCTAssertEqual(Array(viewModel.waveformLevels.suffix(3)), [0, 1, 0.5])
    }

    func testWaveLevel_ignoresQuietRoom() {
        XCTAssertEqual(RecordingViewModel.waveLevel(0), 0)
        XCTAssertEqual(RecordingViewModel.waveLevel(0.25), 0)
        XCTAssertEqual(RecordingViewModel.waveLevel(1), 1)
    }

    private func makeRecording(_ title: String, minutesAgo: Double) -> Recording {
        let recording = Recording(context: context)
        recording.id = UUID()
        recording.title = title
        recording.createdAt = Date().addingTimeInterval(-minutesAgo * 60)
        return recording
    }

    func testRecentNames_skipsUnnamedAndDuplicates() {
        // FR-14
        _ = makeRecording("2026/12/25 10:15", minutesAgo: 1)
        _ = makeRecording("営業定例", minutesAgo: 2)
        _ = makeRecording("インポート 2026/12/25 09:00", minutesAgo: 3)
        _ = makeRecording("山田さん 1on1", minutesAgo: 4)
        _ = makeRecording("営業定例", minutesAgo: 5)
        _ = makeRecording("週次", minutesAgo: 6)
        _ = makeRecording("月次", minutesAgo: 7)
        XCTAssertEqual(RecordingViewModel.recentNames(context: context), ["営業定例", "山田さん 1on1", "週次"])
    }

    func testNamePendingRecording_changesNothingBeforeStop() throws {
        // FR-14：止めた録音がないときは、ほかの録音の名前を変えない。
        let other = makeRecording("営業定例", minutesAgo: 2)
        try context.save()
        RecordingViewModel(recorderService: LevelRecorderService()).namePendingRecording("別の名前", context: context)
        XCTAssertEqual(other.title, "営業定例")
    }
}
