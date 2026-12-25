import AVFoundation
import Combine
import CoreData
import UIKit

enum AudioRecorderError: Error {
    case permissionDenied
    case sessionSetupFailed(Error)
    case recorderInitFailed(Error)
    case recordingDidNotStart
}

@MainActor
class AudioRecorderService: NSObject, ObservableObject {
    static let shared = AudioRecorderService()

    // FR-19：Live Activity・SCR-03双方の状態表示に使う。App Intents（RecordingControlIntents.swift）
    // からも同一インスタンスを操作するためシングルトン化している。RecordingViewModelはこれらをCombineで
    // 購読し、Live Activity側からの操作（一時停止/再開・停止）をアプリ内の状態にも反映させる
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var isRecording: Bool = false

    // FR-02 エラー②：着信などで中断された録音のID。保存と通知はRecordingViewModelが行う。
    @Published private(set) var interruptedRecordingId: UUID?

    private var recorder: AVAudioRecorder?
    // 録れていた秒数の控え。割り込みでOSがファイルを閉じた後は、recorder.currentTimeを使えない。
    private var recordedTime: Double = 0
    private(set) var currentRecordingId: UUID?
    private var sessionObserver: AnyCancellable?
    private var terminationObserver: AnyCancellable?

    // アプリではsharedだけを使う。テストは録音部品を差し替えたサブクラスを作る。
    override init() {
        super.init()
        sessionObserver = NotificationCenter.default
            .publisher(for: AVAudioSession.interruptionNotification)
            .merge(with: NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification))
            .filter(Self.endsRecording)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.recorder != nil else { return }
                self.interruptedRecordingId = self.currentRecordingId
            }
        // FR-02・FR-15：書き出し前の音声を残す。通知から戻るとプロセスが終わるため、後回しにせずここで閉じる。
        // 「録音中」の行は、次回起動時にRecordingRecoveryServiceが直す。
        terminationObserver = NotificationCenter.default
            .publisher(for: UIApplication.willTerminateNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.recorder?.stop() }
            }
    }

    // FR-15：起動時の変換が、録音中のファイルに触れないようにする。
    func isRecording(to url: URL) -> Bool {
        recorder?.url.lastPathComponent == url.lastPathComponent
    }

    // MARK: - 録音の中断（FR-02 エラー②）
    nonisolated static func endsRecording(_ notification: Notification) -> Bool {
        if notification.name == AVAudioSession.mediaServicesWereResetNotification { return true }
        let info = notification.userInfo
        guard info?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return false }
        // 1はappWasSuspended（アプリの休止）。iOS 16で非推奨のため値で比べる。
        return info?[AVAudioSessionInterruptionReasonKey] as? UInt != 1
    }

    // MARK: - 権限確認（iOS 17+）
    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    // FR-02・FR-15：m4aは閉じるまで1秒も読めない。異常終了や電池切れでもそこまでの音声を残すため、
    // 中身をADTSで書き、録音が終わったらRecordingFinalizerでm4aへ直す。
    nonisolated static let recordingSettings: [String: Any] = [
        AVAudioFileTypeKey: Int(kAudioFileAAC_ADTSType),
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: 44100.0,
        AVEncoderBitRateKey: 128000,
        AVNumberOfChannelsKey: 1
    ]

    // MARK: - 録音開始（FR-01）
    func startRecording(context: NSManagedObjectContext) async throws -> Recording {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord,
                                    mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetooth])
            // 着信がバナー表示なら、電話に出るまで録音を止めない。使えなくても録音はできる。
            try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
            try session.setActive(true)
        } catch {
            throw AudioRecorderError.sessionSetupFailed(error)
        }

        let recordingId = UUID()
        let recordingsDir = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordingsDir,
                                                 withIntermediateDirectories: true)
        var fileURL = recordingsDir.appendingPathComponent("\(recordingId.uuidString).m4a")

        do {
            try begin(AVAudioRecorder(url: fileURL, settings: Self.recordingSettings), recordingId: recordingId)
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            deactivateSession()
            throw AudioRecorderError.recorderInitFailed(error)
        }

        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? fileURL.setResourceValues(resourceValues)

        let recording = await context.perform {
            let r = Recording(context: context)
            r.id = recordingId
            r.title = Self.makeTitle()
            r.filePath = fileURL.path
            r.duration = 0.0
            r.createdAt = Date()
            r.status = RecordingStatus.recording.rawValue
            try? context.save()
            return r
        }

        return recording
    }

    func begin(_ newRecorder: AVAudioRecorder, recordingId: UUID) throws {
        newRecorder.isMeteringEnabled = true
        // FR-01：開始できなかった録音を「録音中」と表示しない。
        guard newRecorder.record() else { throw AudioRecorderError.recordingDidNotStart }
        recorder = newRecorder
        recordedTime = 0
        interruptedRecordingId = nil
        currentRecordingId = recordingId
        isRecording = true
    }

    private func deactivateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false)
        // 録音のための設定を、同じセッションを使う再生（FR-06）に残さない。
        try? session.setPrefersNoInterruptionsFromSystemAlerts(false)
    }

    // MARK: - 録音一時停止（FR-13）
    func pauseRecording(recordingId: UUID) {
        guard currentRecordingId == recordingId, let recorder else { return }
        recordedTime = recorder.currentTime
        recorder.pause()
        isPaused = true
    }

    // MARK: - 録音再開（FR-13）
    func resumeRecording(recordingId: UUID) {
        guard currentRecordingId == recordingId, let recorder else { return }
        // FR-02 エラー②：中断後にrecord()を呼ぶと、保存前の音声ファイルを作り直すおそれがある。
        guard interruptedRecordingId != recordingId else { return }
        // 通話中などで再開できなければ一時停止のままにし、録れていない時間を「録音中」と表示しない。
        guard recorder.record() else { return }
        isPaused = false
    }

    // MARK: - 録音停止（FR-02）
    func stopRecording(recordingId: UUID) async -> (fileURL: URL, duration: Double)? {
        guard currentRecordingId == recordingId, let recorder else { return nil }
        let fileURL = recorder.url
        // FR-02・FR-19：時間の読み込みで中断する前に、同じ録音への後続操作を無効にする。
        self.recorder = nil
        currentRecordingId = nil
        // currentTimeは停止前に読む。
        let recordedTime = max(recorder.currentTime, self.recordedTime)
        recorder.stop()
        isPaused = false
        isRecording = false
        deactivateSession()

        // 録音の行は、変換が終わるまで「録音中」のまま。途中で終了しても、次回起動時に復旧と変換を行う。
        await RecordingFinalizer.finalize(fileURL)
        return (fileURL, Self.finalDuration(loaded: await Self.loadDuration(of: fileURL), recordedTime: recordedTime))
    }

    // 1フレームも書かれなかったADTSは0バイトになり、長さを読み込めない。録れた音声はないので0秒とする。
    nonisolated static func loadDuration(of url: URL) async -> Double? {
        if (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 0 { return 0 }
        return try? await AVURLAsset(url: url).load(.duration).seconds
    }

    // FR-02：呼び出し元は0秒の録音を削除する。長さの読み込み失敗を0秒と扱うと、録れている音声まで消える。
    nonisolated static func finalDuration(loaded: Double?, recordedTime: Double) -> Double {
        if let loaded, loaded.isFinite { return loaded }
        return recordedTime.isFinite ? max(0, recordedTime) : 0
    }

    // MARK: - 音量レベル取得（波形アニメーション用）
    func currentAveragePower() -> Float {
        guard let recorder, recorder.isRecording else { return 0 }
        recordedTime = recorder.currentTime
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        return max(0, (power + 60) / 60)
    }

    private static func makeTitle() -> String {
        DateFormatter.recordingTimestamp.string(from: Date())
    }
}
