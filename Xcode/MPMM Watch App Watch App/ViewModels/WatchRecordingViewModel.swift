import SwiftUI

@MainActor
class WatchRecordingViewModel: ObservableObject {
    @Published var elapsedSeconds: Int = 0
    @Published var isRecording: Bool = false
    @Published var isPaused: Bool = false
    @Published var isSyncing: Bool = false
    @Published var error: String? = nil

    private let recorderService = WatchAudioRecorderService.shared
    private var elapsedTimer: Timer?
    private var effectiveStartDate = Date()
    private var pausedElapsedSeconds: Double = 0

    // MARK: - 録音開始
    func startRecording() async {
        let permitted = await recorderService.requestPermission()
        guard permitted else {
            error = "マイクの使用を許可してください"
            return
        }
        do {
            try await recorderService.startRecording()
            isRecording = true
            effectiveStartDate = Date()
            pausedElapsedSeconds = 0
            startTimer()
        } catch {
            self.error = "録音の開始に失敗しました"
        }
    }

    // MARK: - 一時停止・再開
    func pauseRecording() {
        recorderService.pauseRecording()
        isPaused = true
        pausedElapsedSeconds = Date().timeIntervalSince(effectiveStartDate)
        elapsedSeconds = Int(pausedElapsedSeconds)
        elapsedTimer?.invalidate()
    }

    func resumeRecording() {
        recorderService.resumeRecording()
        isPaused = false
        effectiveStartDate = Date().addingTimeInterval(-pausedElapsedSeconds)
        startTimer()
    }

    // MARK: - 停止（iPhoneへの転送はWatchAudioRecorderService内で実行）
    func stopRecording() async {
        elapsedTimer?.invalidate()
        isSyncing = true
        let duration = await recorderService.stopRecording()
        isRecording = false
        isPaused = false
        elapsedSeconds = 0
        isSyncing = false
        if duration <= 0 {
            error = "録音データがありません"
        }
    }

    private func startTimer() {
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.elapsedSeconds = Int(Date().timeIntervalSince(self.effectiveStartDate))
            }
        }
    }
}
