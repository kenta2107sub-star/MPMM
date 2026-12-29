import SwiftUI
import CoreData
import Combine

// MARK: - 再生（FR-06）

@MainActor
final class PlaybackViewModel: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var position: Double = 0
    @Published private(set) var loadError = false

    private let service = AudioPlayerService()
    private var cancellables = Set<AnyCancellable>()

    init() {
        service.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in
                guard let self else { return }
                position = service.duration > 0 ? time / service.duration : 0
            }
            .store(in: &cancellables)

        service.$isPlaying
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isPlaying = $0 }
            .store(in: &cancellables)
    }

    func load(filePath: String) {
        do {
            try service.load(filePath: filePath)
            loadError = false
        } catch {
            loadError = true
        }
    }

    func toggle() {
        if service.isPlaying { service.pause() } else { service.play() }
    }

    func stop() {
        service.stop()
        position = 0
    }

    func seek(to position: Double) {
        service.seek(to: position)
        self.position = position
    }

    func skip(_ seconds: Double) {
        seek(to: Self.position(after: seconds, from: service.currentTime, duration: service.duration))
    }

    nonisolated static func position(after seconds: Double, from current: Double, duration: Double) -> Double {
        duration > 0 ? min(max((current + seconds) / duration, 0), 1) : 0
    }

    // つまみを動かしている間も、離したときの位置が分かるようにする。
    func time(at position: Double) -> String { Self.format(position * service.duration) }
    var totalTime: String { Self.format(service.duration) }

    nonisolated static func format(_ seconds: Double) -> String {
        let total = Int(seconds), h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%02d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

// MARK: - SCR-02

@MainActor
class RecordingDetailViewModel: ObservableObject {
    // 再生位置が動くたびに長い文章まで作り直さないよう、再生の状態は別に持つ。
    let playback = PlaybackViewModel()
    @Published var isTranscribing: Bool = false
    @Published var isSummarizing: Bool = false
    @Published var transcriptionError: TranscriptionDetailError? = nil
    @Published var summaryError: SummaryDetailError? = nil
    @Published var showMethodSheet: Bool = false
    /// 方式選択シートを「議事録だけ」（FR-23）で開くか。
    private(set) var opensMinutesOnly = false
    @Published var showAPIKeyAlert: Bool = false

    private let transcribeOnDevice: @MainActor (UUID, NSManagedObjectContext) async throws -> Void
    private let transcribeInCloud: @MainActor (UUID, NSManagedObjectContext) async throws -> Void
    private let makeMinutes: @MainActor (UUID, NSManagedObjectContext) async throws -> Void
    private let stopOnDevice: @MainActor (UUID) -> Bool
    private let hasAPIKey: @MainActor () -> Bool
    private let autoSummarize: @MainActor (NSManagedObjectContext) async -> Void
    private let summarize: @MainActor (UUID, NSManagedObjectContext) async throws -> Void

    init(
        transcribeOnDevice: @escaping @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await TranscriptionService.shared.transcribe(recordingId: $0, context: $1)
        },
        transcribeInCloud: @escaping @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await CloudTranscriptionService.shared.transcribe(recordingId: $0, context: $1)
        },
        makeMinutes: @escaping @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await CloudTranscriptionService.shared.transcribe(recordingId: $0, context: $1, minutesOnly: true)
        },
        stopOnDevice: @escaping @MainActor (UUID) -> Bool = { TranscriptionService.shared.stop(recordingId: $0) },
        hasAPIKey: @escaping @MainActor () -> Bool = { CloudTranscriptionService.hasAPIKey },
        autoSummarize: @escaping @MainActor (NSManagedObjectContext) async -> Void = {
            await AutoSummarizeService.summarizePendingTranscriptions(context: $0)
        },
        summarize: @escaping @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await SummarizationService.shared.summarize(recordingId: $0, context: $1)
        }
    ) {
        self.transcribeOnDevice = transcribeOnDevice
        self.transcribeInCloud = transcribeInCloud
        self.makeMinutes = makeMinutes
        self.stopOnDevice = stopOnDevice
        self.hasAPIKey = hasAPIKey
        self.autoSummarize = autoSummarize
        self.summarize = summarize
    }

    // MARK: - 文字起こし方式選択（FR-16）
    func presentMethodSheet(minutesOnly: Bool = false) {
        opensMinutesOnly = minutesOnly
        showMethodSheet = true
    }

    // MARK: - 文字起こし（FR-04 / FR-17）
    func startTranscription(method: TranscriptionMethod, recordingId: UUID, context: NSManagedObjectContext) async {
        if method == .minutesOnly { return await startMinutes(recordingId: recordingId, context: context) }
        transcriptionError = nil
        summaryError = nil  // 前の文章の要約の失敗。残すと、やり直しの後も要約タブに出続ける。
        isTranscribing = true
        do {
            if method == .onDevice {
                try await transcribeOnDevice(recordingId, context)
            } else {
                try await transcribeInCloud(recordingId, context)
            }
        } catch is CancellationError {
            // クラウドへ切り替えた。表示と要約は、切り替えた後の処理に任せる。
            return
        } catch TranscriptionServiceError.fileNotFound {
            transcriptionError = .fileNotFound
        } catch CloudTranscriptionError.apiKeyMissing {
            showAPIKeyAlert = true
        } catch CloudTranscriptionError.fileNotFound {
            transcriptionError = .fileNotFound
        } catch CloudTranscriptionError.fileTooLargeForInline {
            transcriptionError = .fileTooLarge
        } catch is CloudTranscriptionError {
            transcriptionError = .cloudProcessingFailed
        } catch {
            transcriptionError = .processingFailed
        }
        isTranscribing = false
        // FR-04 手順8：全文を表示してから要約を続ける。クラウド方式はCloudTranscriptionServiceが結果の保存後に呼ぶ。
        if method == .onDevice, transcriptionError == nil {
            await autoSummarize(context)
        }
    }

    // MARK: - クラウドへの切り替え（FR-04・FR-17）
    // 止めた後でAPIキーがないと分かると、どちらの処理もない録音が残る。先に確かめる。
    // 確認の間にオンデバイスが終わっていたら、料金をかけずにその結果を使う。
    func switchToCloud(recordingId: UUID, context: NSManagedObjectContext) async {
        guard hasAPIKey() else { showAPIKeyAlert = true; return }
        guard stopOnDevice(recordingId) else { return }
        await startTranscription(method: .cloud, recordingId: recordingId, context: context)
    }

    // MARK: - 議事録だけ（FR-23）
    // 送信までの準備だけを待つ。進み具合・結果・失敗の理由は、保存された録音の状態から出す。
    private func startMinutes(recordingId: UUID, context: NSManagedObjectContext) async {
        transcriptionError = nil
        summaryError = nil
        isSummarizing = true
        do {
            try await makeMinutes(recordingId, context)
        } catch CloudTranscriptionError.apiKeyMissing {
            showAPIKeyAlert = true
        } catch {
            print("[FR-23] Failed to prepare minutes")
        }
        isSummarizing = false
    }

    // MARK: - 要約（FR-05）
    func startSummarization(recordingId: UUID, context: NSManagedObjectContext) async {
        summaryError = nil
        isSummarizing = true
        do {
            try await summarize(recordingId, context)
        } catch SummarizationError.apiKeyMissing {
            showAPIKeyAlert = true
        } catch SummarizationError.emptyTranscription {
            summaryError = .emptyTranscription
        } catch SummarizationError.quotaExhausted {
            summaryError = .quotaExhausted
        } catch SummarizationError.truncated {
            summaryError = .truncated
        } catch SummarizationError.httpError(let code) {
            summaryError = .httpError(code)
        } catch SummarizationError.networkError {
            summaryError = .networkError
        } catch {
            summaryError = .parseFailed
        }
        // 作り直しの失敗では今の要約を見せ続ける。理由はRecording.lastErrorDetailから出す（FR-05）。
        if Summary.fetch(for: recordingId, context: context)?.text?.isEmpty == false { summaryError = nil }
        isSummarizing = false
    }
}

// MARK: - エラー型

enum TranscriptionDetailError: Equatable {
    case processingFailed
    case cloudProcessingFailed
    case fileNotFound
    case fileTooLarge
    case httpError(Int)  // SummaryDetailErrorとの対称性のために追加（コードレビュー🟡5対応）

    var message: String {
        switch self {
        case .processingFailed: return "文字起こしに失敗しました。もう一度試してください。"
        case .cloudProcessingFailed: return "クラウド文字起こしに失敗しました。もう一度試してください。"
        case .fileNotFound: return "音声ファイルが見つかりません。"
        case .fileTooLarge: return "音声ファイルのサイズが上限を超えています。"
        case .httpError(let code): return "文字起こしに失敗しました（エラーコード: \(code)）。もう一度試してください。"
        }
    }

    var canRetry: Bool {
        switch self {
        // 上限超過は、方式選択に戻ってオンデバイスを選べば実行できる（FR-17 エラー④）。
        case .processingFailed, .cloudProcessingFailed, .fileTooLarge, .httpError: return true
        case .fileNotFound: return false
        }
    }
}

enum SummaryDetailError: Equatable {
    case networkError
    case httpError(Int)
    case parseFailed
    case emptyTranscription
    case quotaExhausted
    case truncated

    static func == (lhs: SummaryDetailError, rhs: SummaryDetailError) -> Bool {
        switch (lhs, rhs) {
        case (.networkError, .networkError): return true
        case (.parseFailed, .parseFailed): return true
        case (.emptyTranscription, .emptyTranscription): return true
        case (.quotaExhausted, .quotaExhausted): return true
        case (.truncated, .truncated): return true
        case (.httpError(let a), .httpError(let b)): return a == b
        default: return false
        }
    }

    var message: String {
        switch self {
        case .networkError: return "ネットワーク接続を確認し、もう一度試してください。"
        case .quotaExhausted: return "APIのクレジットが不足しています。Google AI Studioで残高を確認してください。"
        case .httpError(let code): return "要約に失敗しました（エラーコード: \(code)）。もう一度試してください。"
        case .parseFailed: return "要約の取得に失敗しました。もう一度試してください。"
        case .truncated: return "要約が途中で切れたため、保存しませんでした。もう一度試すと、また料金がかかります。"
        case .emptyTranscription: return "文字起こし結果がありません。先に文字起こしを実行してください。"
        }
    }

    var canRetry: Bool {
        switch self {
        case .networkError, .httpError, .parseFailed, .truncated: return true
        default: return false
        }
    }
}
