import AVFoundation
import WatchConnectivity

@MainActor
class WatchAudioRecorderService: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchAudioRecorderService()

    @Published private(set) var isRecording: Bool = false
    @Published private(set) var isPaused: Bool = false

    private var recorder: AVAudioRecorder?
    private var currentFileURL: URL?
    private var currentRecordingId: UUID?
    private var recordingStartDate: Date?

    private override init() {
        super.init()
    }

    func activateSession() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if let error {
            print("[WatchAudioRecorderService Error]: activation failed - \(error.localizedDescription)")
        }
    }

    // MARK: - 権限確認
    // watchOS 10+限定のAVAudioApplication.requestRecordPermission()は使えないため
    // （実機がApple Watch Series 3・watchOS 8.8.2のため）、watchOS 4.0から存在する
    // コンプリーションハンドラ形式のAPIをasync/awaitでラップする
    func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    // MARK: - 録音開始（FR-20）
    func startRecording() async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default)
        try session.setActive(true)

        let recordingId = UUID()
        let recordingsDir = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        let fileURL = recordingsDir.appendingPathComponent("\(recordingId.uuidString).m4a")

        // FR-01と同一設定（iPhone側と統一・ユーザー確認済み）
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100.0,
            AVEncoderBitRateKey: 128000,
            AVNumberOfChannelsKey: 1
        ]
        recorder = try AVAudioRecorder(url: fileURL, settings: settings)
        recorder?.record()

        currentFileURL = fileURL
        currentRecordingId = recordingId
        recordingStartDate = Date()
        isRecording = true
    }

    // MARK: - 一時停止・再開（FR-20）
    func pauseRecording() {
        recorder?.pause()
        isPaused = true
    }

    func resumeRecording() {
        recorder?.record()
        isPaused = false
    }

    // MARK: - 停止・iPhoneへの転送（FR-20）
    @discardableResult
    func stopRecording() async -> Double {
        guard let recorder, let fileURL = currentFileURL,
              let recordingId = currentRecordingId, let startDate = recordingStartDate else { return 0 }
        recorder.stop()
        self.recorder = nil
        isPaused = false
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false)

        let asset = AVURLAsset(url: fileURL)
        let duration = (try? await asset.load(.duration))?.seconds ?? 0

        if duration > 0 {
            transferToPhone(fileURL: fileURL, recordingId: recordingId, createdAt: startDate, duration: duration)
        } else {
            // FR-20 エラー②：録音データなし。iPhoneへは転送しない
            try? FileManager.default.removeItem(at: fileURL)
        }

        currentFileURL = nil
        currentRecordingId = nil
        recordingStartDate = nil
        return duration
    }

    private func transferToPhone(fileURL: URL, recordingId: UUID, createdAt: Date, duration: Double) {
        guard WCSession.default.activationState == .activated else { return }
        let metadata: [String: Any] = [
            "recordingId": recordingId.uuidString,
            "createdAt": createdAt.timeIntervalSince1970,
            "duration": duration,
            "title": Self.makeTitle(from: createdAt)
        ]
        // transferFileはシステムがキューイング・再送を管理する（iPhone未接続でも失われない。FR-20エラー③参照）
        WCSession.default.transferFile(fileURL, metadata: metadata)
    }

    private static func makeTitle(from date: Date) -> String {
        // FR-01の自動生成タイトルと同一フォーマット
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return f.string(from: date)
    }
}
