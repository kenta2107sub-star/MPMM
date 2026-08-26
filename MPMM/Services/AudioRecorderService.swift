import AVFoundation
import CoreData

enum AudioRecorderError: Error {
    case permissionDenied
    case sessionSetupFailed(Error)
    case recorderInitFailed(Error)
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
    private(set) var currentFileURL: URL?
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
            recorder = try AVAudioRecorder(url: fileURL, settings: settings)
            recorder?.isMeteringEnabled = true
            recorder?.record()
        } catch {
            throw AudioRecorderError.recorderInitFailed(error)
        }

        currentFileURL = fileURL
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
    func pauseRecording() {
        recorder?.pause()
        isPaused = true
    }

    // MARK: - 録音再開（FR-13）
    func resumeRecording() {
        recorder?.record()
        isPaused = false
    }

    // MARK: - 録音停止（FR-02）
    @discardableResult
    func stopRecording() async -> Double {
        guard let recorder, let fileURL = currentFileURL else { return 0 }
        recorder.stop()
        self.recorder = nil
        isPaused = false
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false)

        let asset = AVURLAsset(url: fileURL)
        let duration = try? await asset.load(.duration)
        return duration?.seconds ?? 0
    }

    // MARK: - 音量レベル取得（波形アニメーション用）
    func currentAveragePower() -> Float {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        return max(0, (power + 60) / 60)
    }

    private static func makeTitle() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return f.string(from: Date())
    }
}
