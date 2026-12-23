import SwiftUI
import CoreData
import Combine

@MainActor
class RecordingDetailViewModel: ObservableObject {
    @Published var isPlaying: Bool = false
    @Published var playbackPosition: Double = 0
    @Published var isTranscribing: Bool = false
    @Published var isSummarizing: Bool = false
    @Published var transcriptionError: TranscriptionDetailError? = nil
    @Published var summaryError: SummaryDetailError? = nil
    @Published var playerLoadError: Bool = false
    @Published var showMethodSheet: Bool = false
    @Published var showAPIKeyAlert: Bool = false

    let playerService = AudioPlayerService()
    private var cancellables = Set<AnyCancellable>()
    private let transcribeOnDevice: @MainActor (UUID, NSManagedObjectContext) async throws -> Void
    private let autoSummarize: @MainActor (NSManagedObjectContext) async -> Void

    init(
        transcribeOnDevice: @escaping @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await TranscriptionService.shared.transcribe(recordingId: $0, context: $1)
        },
        autoSummarize: @escaping @MainActor (NSManagedObjectContext) async -> Void = {
            await AutoSummarizeService.summarizePendingTranscriptions(context: $0)
        }
    ) {
        self.transcribeOnDevice = transcribeOnDevice
        self.autoSummarize = autoSummarize
        playerService.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in
                guard let self else { return }
                let dur = self.playerService.duration
                self.playbackPosition = dur > 0 ? time / dur : 0
            }
            .store(in: &cancellables)

        playerService.$isPlaying
            .receive(on: DispatchQueue.main)
            .sink { [weak self] playing in
                self?.isPlaying = playing
            }
            .store(in: &cancellables)
    }

    // MARK: - 再生（FR-06）
    func loadAudio(filePath: String) {
        do {
            try playerService.load(filePath: filePath)
        } catch {
            playerLoadError = true
        }
    }

    func togglePlayback() {
        if playerService.isPlaying {
            playerService.pause()
        } else {
            playerService.play()
        }
    }

    func stopPlayback() {
        playerService.stop()
        playbackPosition = 0
    }

    func seek(to position: Double) {
        playerService.seek(to: position)
        playbackPosition = position
    }

    var formattedCurrentTime: String { formatTime(playerService.currentTime) }
    var formattedDuration: String { formatTime(playerService.duration) }

    private func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    // MARK: - 文字起こし方式選択（FR-16）
    func presentMethodSheet() {
        showMethodSheet = true
    }

    // MARK: - 文字起こし（FR-04 / FR-17）
    func startTranscription(method: TranscriptionMethod, recordingId: UUID, context: NSManagedObjectContext) async {
        transcriptionError = nil
        isTranscribing = true
        do {
            switch method {
            case .onDevice:
                try await transcribeOnDevice(recordingId, context)
            case .cloud:
                try await CloudTranscriptionService.shared.transcribe(recordingId: recordingId, context: context)
            }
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

    // MARK: - 要約（FR-05）
    func startSummarization(recordingId: UUID, context: NSManagedObjectContext) async {
        summaryError = nil
        isSummarizing = true
        do {
            try await SummarizationService.shared.summarize(recordingId: recordingId, context: context)
        } catch SummarizationError.apiKeyMissing {
            showAPIKeyAlert = true
        } catch SummarizationError.emptyTranscription {
            summaryError = .emptyTranscription
        } catch SummarizationError.quotaExhausted {
            summaryError = .quotaExhausted
        } catch SummarizationError.httpError(let code) {
            summaryError = .httpError(code)
        } catch SummarizationError.networkError {
            summaryError = .networkError
        } catch {
            summaryError = .parseFailed
        }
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

    static func == (lhs: SummaryDetailError, rhs: SummaryDetailError) -> Bool {
        switch (lhs, rhs) {
        case (.networkError, .networkError): return true
        case (.parseFailed, .parseFailed): return true
        case (.emptyTranscription, .emptyTranscription): return true
        case (.quotaExhausted, .quotaExhausted): return true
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
        case .emptyTranscription: return "文字起こし結果がありません。先に文字起こしを実行してください。"
        }
    }

    var canRetry: Bool {
        switch self {
        case .networkError, .httpError, .parseFailed: return true
        default: return false
        }
    }
}
