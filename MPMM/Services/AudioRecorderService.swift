import AVFoundation
import CoreData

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

    private var recorder: AVAudioRecorder?
    private var elapsedAtPause: Double = 0
    private(set) var currentRecordingId: UUID?

    private override init() {
        super.init()
    }

    // MARK: - 権限確認（iOS 17+）
    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    // MARK: - 録音開始（FR-01）
    func startRecording(context: NSManagedObjectContext) async throws -> Recording {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord,
                                    mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetooth])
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

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100.0,
            AVEncoderBitRateKey: 128000,
            AVNumberOfChannelsKey: 1
        ]
        do {
            let newRecorder = try AVAudioRecorder(url: fileURL, settings: settings)
            newRecorder.isMeteringEnabled = true
            // FR-01：開始できなかった録音を「録音中」と表示しない。
            guard newRecorder.record() else { throw AudioRecorderError.recordingDidNotStart }
            recorder = newRecorder
            elapsedAtPause = 0
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            try? session.setActive(false)
            throw AudioRecorderError.recorderInitFailed(error)
        }

        currentRecordingId = recordingId
        isRecording = true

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

    // MARK: - 録音一時停止（FR-13）
    func pauseRecording(recordingId: UUID) {
        guard currentRecordingId == recordingId, let recorder else { return }
        elapsedAtPause = recorder.currentTime
        recorder.pause()
        isPaused = true
    }

    // MARK: - 録音再開（FR-13）
    func resumeRecording(recordingId: UUID) {
        guard currentRecordingId == recordingId, let recorder else { return }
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
        let recordedTime = max(recorder.currentTime, elapsedAtPause)
        recorder.stop()
        isPaused = false
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false)

        let asset = AVURLAsset(url: fileURL)
        let loaded = try? await asset.load(.duration).seconds
        return (fileURL, Self.finalDuration(loaded: loaded, recordedTime: recordedTime))
    }

    // FR-02：呼び出し元は0秒の録音を削除する。長さの読み込み失敗を0秒と扱うと、録れている音声まで消える。
    nonisolated static func finalDuration(loaded: Double?, recordedTime: Double) -> Double {
        if let loaded, loaded.isFinite { return loaded }
        return recordedTime.isFinite ? max(0, recordedTime) : 0
    }

    // MARK: - 音量レベル取得（波形アニメーション用）
    func currentAveragePower() -> Float {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        return max(0, (power + 60) / 60)
    }

    private static func makeTitle() -> String {
        DateFormatter.recordingTimestamp.string(from: Date())
    }
}
