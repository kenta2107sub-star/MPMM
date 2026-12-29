# 詳細設計書

> **プロジェクト名**：MPMM（My Personal Meeting Minutes）
> **対象フェーズ**：Phase 1（MVP）本実装用
> **このドキュメントの用途**：Claude Codeが本実装（Core Data・Service・ViewModel・View）を行うための仕様書。
> **逆算元のファイル**：
> - `MPMM_basic_design.md`（データモデル・画面仕様・エラー定義）
> - `MPMM_requirements.md`（FR一覧・NF・エラー定義）
> - モックコード（MPMM/Views/・MPMM/MockData/）
> **関連ドキュメント**：
> - `MPMM_architecture.md`（技術スタック・ディレクトリ構成）
> **次のステップ**：このドキュメントと architecture.md を Claude Code に渡して本実装を開始する
>
> ⚠️ **コード例の扱い**：コード例は書いた時点の抜粋。`MPMM/` のソースと食い違う場合は、ソースを正とする。
>
> ⚠️ **ビルド環境注記**：architecture.md には「Xcode 16+」と記載があるが、現在の開発環境は Xcode 15.2（macOS 13.7.8）。
> **Deployment Target：iOS 17.0**（ユーザーの実機は iOS 26.5 のため、iOS 16 対応は不要）。iOS 17 以降の API（`AVAudioApplication`・`onChange` 2引数構文等）をそのまま使用すること。`#available(iOS 17, *)` の分岐は不要。

---

## 1. Core Data スキーマ

### 1-1. エンティティ定義（MPMM.xcdatamodeld）

Xcode の Core Data Editor で以下の通り設定する。NSManagedObject サブクラスの自動生成は **OFF**（Codegen: Manual/None）にし、手動で拡張ファイルを作成する。

#### Recording エンティティ

| 属性名 | Core Data 型 | Optional | デフォルト値 | 説明 |
|---|---|---|---|---|
| `id` | UUID | No | なし（コードで UUID() を付与） | 主キー |
| `title` | String | No | なし | 「yyyy/MM/dd HH:mm」形式 |
| `filePath` | String | No | なし | Documents/recordings/{UUID}.m4a の絶対パス |
| `duration` | Double | No | `0.0` | 録音時間（秒）。停止後に更新 |
| `createdAt` | Date | No | なし（コードで Date() を付与） | 録音開始日時 |
| `status` | String | No | `"idle"` | RecordingStatus の rawValue |
| `lastErrorDetail` | String | **Yes** | なし | 直近の失敗の詳細メッセージ（HTTPステータスコード等）。バックグラウンド経由の失敗（FR-17クラウド文字起こし・FR-18自動要約）はViewModelを経由しないため、詳細をここに残して `RecordingDetailView` のエラーの案内で表示する。成功時・エラー以外の状態遷移時は `nil` にクリアする（コードレビュー🟡1対応・2026-08-25追加） |

#### Transcription エンティティ

| 属性名 | Core Data 型 | Optional | デフォルト値 | 説明 |
|---|---|---|---|---|
| `id` | UUID | No | なし | 主キー |
| `recordingId` | UUID | No | なし | 対応する Recording の id |
| `text` | String | No | なし | 文字起こし結果テキスト |
| `createdAt` | Date | No | なし | 文字起こし実行日時 |
| `isEdited` | Boolean | No | `false` | 手動編集済みフラグ |

#### Summary エンティティ

| 属性名 | Core Data 型 | Optional | デフォルト値 | 説明 |
|---|---|---|---|---|
| `id` | UUID | No | なし | 主キー |
| `recordingId` | UUID | No | なし | 対応する Recording の id |
| `text` | String | No | なし | 要約テキスト（Markdown形式） |
| `createdAt` | Date | No | なし | 要約実行日時 |

> **リレーションシップ不使用の理由**：将来の Widget Extension への Core Data 共有拡張時の柔軟性確保のため、UUID で紐づける（architecture.md 参照）。

---

### 1-2. ER図

```
Recording (1) ──────< (0..1) Transcription
   id ─────────────────── recordingId

Recording (1) ──────< (0..1) Summary
   id ─────────────────── recordingId
```

---

### 1-3. PersistenceController.swift

```swift
import CoreData

class PersistenceController {
    static let shared = PersistenceController()
    static let preview = PersistenceController(inMemory: true)

    let container: NSPersistentContainer

    init(inMemory: Bool = false) {
        container = NSPersistentContainer(name: "MPMM")
        if inMemory {
            container.persistentStoreDescriptions.first?.url = URL(fileURLWithPath: "/dev/null")
        }
        container.loadPersistentStores { _, error in
            if let error {
                fatalError("[CoreData Error]: \(error)")
            }
        }
        container.viewContext.automaticallyMergesChangesFromParent = true
    }

    var viewContext: NSManagedObjectContext { container.viewContext }

    func save() {
        let context = viewContext
        guard context.hasChanges else { return }
        do {
            try context.save()
        } catch {
            print("[CoreData Error]: \(error)")
        }
    }
}
```

---

### 1-4. Recording+Extensions.swift

```swift
import SwiftUI
import CoreData

// MARK: - NSManagedObject サブクラス（手動定義）

@objc(Recording)
public class Recording: NSManagedObject {
    @NSManaged public var id: UUID?
    @NSManaged public var title: String?
    @NSManaged public var filePath: String?
    @NSManaged public var duration: Double
    @NSManaged public var createdAt: Date?
    @NSManaged public var status: String?
    @NSManaged public var lastErrorDetail: String?   // 直近の失敗の詳細（コードレビュー🟡1対応）
}

@objc(Transcription)
public class Transcription: NSManagedObject {
    @NSManaged public var id: UUID?
    @NSManaged public var recordingId: UUID?
    @NSManaged public var text: String?
    @NSManaged public var createdAt: Date?
    @NSManaged public var isEdited: Bool
}

@objc(Summary)
public class Summary: NSManagedObject {
    @NSManaged public var id: UUID?
    @NSManaged public var recordingId: UUID?
    @NSManaged public var text: String?
    @NSManaged public var createdAt: Date?
}

// MARK: - Recording 拡張

extension Recording: Identifiable {
    var statusEnum: RecordingStatus {
        RecordingStatus(rawValue: status ?? "idle") ?? .idle
    }

    // 一覧で時刻と並べても長さと分かるよう、単位を付ける（FR-03）
    var formattedDuration: String {
        let total = Int(duration), h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return "\(h)時間" + (m > 0 ? "\(m)分" : "") }
        if m > 0 { return "\(m)分" + (s > 0 ? "\(s)秒" : "") }
        return "\(s)秒"
    }

    var formattedCreatedAt: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return f.string(from: createdAt ?? Date())
    }

    // @FetchRequest 用のデフォルト SortDescriptor
    static func fetchRequest(sortedByCreatedAt ascending: Bool = false) -> NSFetchRequest<Recording> {
        let request = NSFetchRequest<Recording>(entityName: "Recording")
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: ascending)]
        return request
    }
}

// MARK: - Transcription / Summary フェッチ用ヘルパー

extension Transcription {
    static func fetch(for recordingId: UUID, context: NSManagedObjectContext) -> Transcription? {
        let request = NSFetchRequest<Transcription>(entityName: "Transcription")
        request.predicate = NSPredicate(format: "recordingId == %@", recordingId as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }
}

extension Summary {
    static func fetch(for recordingId: UUID, context: NSManagedObjectContext) -> Summary? {
        let request = NSFetchRequest<Summary>(entityName: "Summary")
        request.predicate = NSPredicate(format: "recordingId == %@", recordingId as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }
}
```

---

## 2. サービス層定義

### 2-1. KeychainService.swift

```swift
import Security
import Foundation

enum KeychainError: Error {
    case saveFailed(OSStatus)
}

class KeychainService {
    static func save(key: String, value: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: key
        ]
        let data = Data(value.utf8)
        var item = query
        item[kSecValueData] = data
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        }
        guard status == errSecSuccess else {
            throw KeychainError.saveFailed(status)
        }
    }

    static func load(key: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: key,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    static func delete(key: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}
```

---

### 2-2. AudioRecorderService.swift

録音中のファイルは、名前は `.m4a`、中身はADTSで書く（`recordingSettings`）。`stopRecording` は、長さを読む前に `RecordingFinalizer.finalize(_:)` でm4aへ直す（8-10節）。

```swift
import AVFoundation
import CoreData

enum AudioRecorderError: Error {
    case permissionDenied
    case sessionSetupFailed(Error)
    case recorderInitFailed(Error)
    case durationZero
}

class AudioRecorderService: NSObject {
    private var recorder: AVAudioRecorder?
    private(set) var currentFileURL: URL?
    private(set) var currentRecordingId: UUID?

    // MARK: - 権限確認（iOS 17+）
    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    // MARK: - 録音開始（FR-01）
    // 戻り値：Core Data に保存した Recording オブジェクト
    func startRecording(context: NSManagedObjectContext) async throws -> Recording {
        // AVAudioSession 設定
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord,
                                    mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
        } catch {
            throw AudioRecorderError.sessionSetupFailed(error)
        }

        // ファイルURL 生成
        let recordingId = UUID()
        let recordingsDir = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordingsDir,
                                                 withIntermediateDirectories: true)
        let fileURL = recordingsDir.appendingPathComponent("\(recordingId.uuidString).m4a")

        // AVAudioRecorder 初期化
        let settings: [String: Any] = [
            AVAudioFileTypeKey: Int(kAudioFileAAC_ADTSType),  // 途中で終わっても読める形式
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

        // Core Data に Recording 保存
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

        // iCloud バックアップ除外
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? fileURL.setResourceValues(resourceValues)

        return recording
    }

    // MARK: - 録音停止（FR-02）
    // 戻り値：duration（秒）
    func stopRecording() throws -> Double {
        guard let recorder, let fileURL = currentFileURL else { return 0 }
        recorder.stop()
        self.recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false)

        let asset = AVURLAsset(url: fileURL)
        let duration = asset.duration.seconds
        return duration
    }

    // MARK: - 録音一時停止（FR-13）
    func pauseRecording() {
        recorder?.pause()
    }

    // MARK: - 録音再開（FR-13）
    func resumeRecording() {
        recorder?.record()
    }

    // MARK: - 現在の音量レベル取得（波形アニメーション用）
    // 戻り値：0.0 〜 1.0 に正規化した音量
    func currentAveragePower() -> Float {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        // -60dB 〜 0dB を 0.0 〜 1.0 に変換
        let normalized = max(0, (power + 60) / 60)
        return normalized
    }

    // MARK: - タイトル生成ヘルパー
    private static func makeTitle() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return "録音 \(f.string(from: Date()))"
    }
}
```

---

### 2-3. AudioPlayerService.swift

```swift
import AVFoundation

enum AudioPlayerError: Error {
    case fileNotFound
    case initFailed(Error)
}

class AudioPlayerService: NSObject, ObservableObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?

    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0

    private var timer: Timer?

    // MARK: - 初期化（FR-06）
    func load(filePath: String) throws {
        let url = URL(fileURLWithPath: filePath)
        guard FileManager.default.fileExists(atPath: filePath) else {
            throw AudioPlayerError.fileNotFound
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(contentsOf: url)
            player?.delegate = self
            player?.prepareToPlay()
            duration = player?.duration ?? 0
        } catch {
            throw AudioPlayerError.initFailed(error)
        }
    }

    func play() {
        player?.play()
        isPlaying = true
        startTimer()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        stopTimer()
    }

    func stop() {
        player?.stop()
        player?.currentTime = 0
        isPlaying = false
        currentTime = 0
        stopTimer()
    }

    // position: 0.0 〜 1.0
    func seek(to position: Double) {
        guard let player else { return }
        player.currentTime = position * player.duration
        currentTime = player.currentTime
    }

    // MARK: - AVAudioPlayerDelegate
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        isPlaying = false
        currentTime = 0
        player.currentTime = 0
        stopTimer()
    }

    // MARK: - タイマー
    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.currentTime = self?.player?.currentTime ?? 0
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
```

---

### 2-4. TranscriptionService.swift

モデルの準備（FR-00）は、保存済みのモデルがあれば通信しない。

- `WhisperKit(model:)` は、モデルが保存済みでも配布元（Hugging Face）へファイルの一覧を取りに行く。起動のたびに呼ぶと、返事が来るまでオーバーレイが出続け、圏外では必ず失敗する
- 準備に成功したら、保存先を書類フォルダからの相対パスで `UserDefaults` に覚える。キーにモデル名を含め、モデルを変えたときに古い保存先を使わない
- 次回は、覚えた保存先に必要なファイルが揃っていれば `modelFolder` を渡して作る。`load: false` を付けないと、起動時に約1GBの読み込みが始まる。読み込みは最初の文字起こしのときにWhisperKitが行う
- `isInitializing`（オーバーレイの表示条件）は、ダウンロードの呼び出し中だけ `true` にする

```swift
import Foundation
import CoreData
import UIKit
import WhisperKit

enum TranscriptionServiceError: Error {
    case modelNotReady
    case fileNotFound(String)
    case transcriptionFailed(Error)
}

@MainActor
class TranscriptionService: ObservableObject {
    static let shared = TranscriptionService()

    @Published var isModelReady: Bool = false
    @Published var isInitializing: Bool = false

    private var whisperKit: WhisperKit?
    private var initialization: Task<Void, Error>?
    private let defaults: UserDefaults
    private let documentsDirectory: URL
    private let downloadModel: @MainActor () async throws -> WhisperKit

    private static let modelName = "openai_whisper-large-v3_turbo"
    // モデルを変えたときに古い保存先を使わないよう、モデル名を含める。
    private static let modelFolderKey = "whisperModelFolder.\(modelName)"
    private static let requiredModelFiles = ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"]

    init(
        defaults: UserDefaults = .standard,
        documentsDirectory: URL = .documentsDirectory,
        downloadModel: @escaping @MainActor () async throws -> WhisperKit = {
            try await WhisperKit(model: TranscriptionService.modelName)
        }
    ) {
        self.defaults = defaults
        self.documentsDirectory = documentsDirectory
        self.downloadModel = downloadModel
    }

    // 保存済みのモデルを通信せずに使う。load: falseを付けないと、ここで約1GBの読み込みが始まる。
    // 読み込みは、最初の文字起こしのときにWhisperKitが行う。
    static func openSavedModel(at folder: URL) async throws -> WhisperKit {
        try await WhisperKit(modelFolder: folder.path, load: false)
    }

    // MARK: - 初期化（FR-00）
    func initialize() async throws {
        guard !isModelReady else { return }
        // FR-00：起動時の準備中に文字起こしが始まっても、約950MBのモデルを二重に読み込まず同じ処理の完了を待つ。
        if let initialization { return try await initialization.value }
        let task = Task {
            defer {
                isInitializing = false
                initialization = nil
            }
            if let folder = savedModelFolder() {
                whisperKit = try await Self.openSavedModel(at: folder)
            } else {
                // WhisperKit(model:)は保存済みでも配布元へ一覧を取りに行くため、待つ間は操作を止める。
                isInitializing = true
                let downloaded = try await downloadModel()
                rememberModelFolder(downloaded.modelFolder)
                whisperKit = downloaded
            }
            isModelReady = true
        }
        initialization = task
        try await task.value
    }

    private func savedModelFolder() -> URL? {
        guard let path = defaults.string(forKey: Self.modelFolderKey) else { return nil }
        let folder = documentsDirectory.appendingPathComponent(path, isDirectory: true)
        let isComplete = Self.requiredModelFiles.allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        return isComplete ? folder : nil
    }

    // アプリの更新で書類フォルダの絶対パスが変わるため、書類フォルダからの相対パスで覚える。
    private func rememberModelFolder(_ folder: URL?) {
        let base = documentsDirectory.path + "/"
        guard let path = folder?.path, path.hasPrefix(base) else { return }
        defaults.set(String(path.dropFirst(base.count)), forKey: Self.modelFolderKey)
    }

    // MARK: - 文字起こし実行（FR-04）
    func transcribe(recordingId: UUID, context: NSManagedObjectContext) async throws {
        if !isModelReady { try await initialize() }
        guard let whisperKit else {
            throw TranscriptionServiceError.modelNotReady
        }

        // バックグラウンド処理時間をiOSにリクエスト（最大約3分）
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "MPMM.transcription") {
            UIApplication.shared.endBackgroundTask(bgTask)
        }
        defer { UIApplication.shared.endBackgroundTask(bgTask) }

        let input: (objectID: NSManagedObjectID, filePath: String, duration: Double)? = try await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
            req.fetchLimit = 1
            guard let recording = try context.fetch(req).first else { return nil }
            let filePath = recording.audioFilePath ?? ""
            guard FileManager.default.fileExists(atPath: filePath) else {
                recording.failTranscription("音声ファイルが見つかりません。", in: context)
                try? context.save()
                throw TranscriptionServiceError.fileNotFound(filePath)
            }
            recording.status = RecordingStatus.transcribing.rawValue
            recording.lastErrorDetail = nil
            try context.save()
            return (recording.objectID, filePath, recording.duration)
        }
        guard let input else { return }

        // NF-08：処理時間を計測し、FR-16の推定時間表示に使う実測係数として記録する
        let startTime = Date()

        let decodeOptions = DecodingOptions(language: "ja")
        let results = await whisperKit.transcribe(audioPaths: [input.filePath], decodeOptions: decodeOptions)
        let text = results.compactMap { $0 }.flatMap { $0 }.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)

        let elapsed = Date().timeIntervalSince(startTime)
        let saved = try await Self.saveResult(text, for: input.objectID, context: context)
        guard saved else { return }

        TranscriptionEstimator.recordOnDeviceSample(durationSeconds: input.duration, elapsedSeconds: elapsed)

        if text.isEmpty {
            let error = NSError(domain: "WhisperKit", code: -1, userInfo: [NSLocalizedDescriptionKey: "文字起こし結果が空でした"])
            print("[WhisperKit Error]: \(error.localizedDescription)")
            throw TranscriptionServiceError.transcriptionFailed(error)
        }
    }

    // FR-04 / FR-12：処理中に削除された録音へ、結果やエラー状態を保存しない。
    static func saveResult(
        _ text: String, for recordingObjectID: NSManagedObjectID, context: NSManagedObjectContext,
        partialTranscripts: PartialTranscriptStore = .init()
    ) async throws -> Bool {
        try await context.perform {
            let request = NSFetchRequest<Recording>(entityName: "Recording")
            request.predicate = NSPredicate(format: "SELF == %@", recordingObjectID)
            request.fetchLimit = 1
            guard let recording = try context.fetch(request).first,
                  let recordingId = recording.id else { return false }

            if text.isEmpty {
                recording.failTranscription("文字起こしに失敗しました。もう一度試してください。", in: context)
                try context.save()
                return true
            }
            if let existing = Transcription.fetch(for: recordingId, context: context) {
                existing.text = text
                existing.isEdited = false
                existing.createdAt = Date()
            } else {
                let t = Transcription(context: context)
                t.id = UUID()
                t.recordingId = recordingId
                t.text = text
                t.createdAt = Date()
                t.isEdited = false
            }
            recording.status = RecordingStatus.transcribed.rawValue
            recording.lastErrorDetail = nil
            try context.save()
            partialTranscripts.set(false, for: recordingId)
            return true
        }
    }
}
```

---

### 2-4-1. TranscriptionService.swift 追加分（NF-08：処理時間の自己計測）

`transcribe()` の開始時刻・終了時刻を計測し、`(録音時間, 処理時間)` のペアを直近5件まで `UserDefaults` に保存する。FR-16の推定時間表示（`TranscriptionEstimator`、3-3節参照）が参照する。

```swift
// TranscriptionService.transcribe() 内、WhisperKit実行の前後に追加

let startTime = Date()
// ...既存のwhisperKit.transcribe呼び出し...
let elapsed = Date().timeIntervalSince(startTime)
TranscriptionEstimator.recordOnDeviceSample(durationSeconds: recording.duration, elapsedSeconds: elapsed)
```

---

### 2-6. CloudTranscriptionService.swift（FR-17）

`Services/CloudTranscriptionService.swift` に定義する。background URLSessionを使い、アプリがバックグラウンド・終了状態でもGemini APIへの音声アップロードと結果取得を継続する。

#### 設計の要点

- `URLSessionConfiguration.background(withIdentifier: "com.hoshikenta.MPMM.cloudTranscription")` で構成したセッションを使う
- background URLSessionは `data(for:)` のようなasync/await便利APIを使えないため、`URLSessionDataDelegate` / `URLSessionTaskDelegate` を実装したデリゲートクラスでレスポンスを受け取る
- アプリ終了後に転送が完了した場合、iOSは `application(_:handleEventsForBackgroundURLSession:completionHandler:)`（`@UIApplicationDelegateAdaptor` 経由、4-2節参照）でアプリをバックグラウンド起動する。保存しておいた `completionHandler` は、セッションの `urlSessionDidFinishEvents(forBackgroundURLSession:)` デリゲートメソッド内で呼び出す
- デリゲートの処理は `delegateQueue: .main` で受け、`MainActor.assumeIsolated` の中でその場で行う。応答データの受け取り・結果の保存・イベント配信の完了を同じ直列キューに並べ、結果を保存し終える前に `completionHandler` を呼ばないため。`Task { @MainActor in }` で後回しにすると、この順番が保証されない
- **アップロード用一時ファイルは `NSTemporaryDirectory`（tmp）に置かない。** Appleの公式ドキュメント（File System Basics）およびDeveloper Forumsで明記されている通り、tmpディレクトリの内容はアプリがバックグラウンド・終了状態の間に消去される保証がある。background URLSessionは転送タイミングをOSが独自に決めるため、tmpに置いたファイルが実際の転送前に消え、アップロードが失敗する（実機テストで確認済み：完全終了していなくても軽いバックグラウンド化だけで断続的に失敗する事象の原因）。代わりに `Application Support/PendingUploads/` 配下の永続ディレクトリに書き出す
- **74MBを超える音声は、軽くしたコピーを送る（2026-12-23追加）**：Gemini APIの上限100MBはリクエスト全体にかかる。以前は変換前のサイズを100MBと比べていたため、約74〜100MBの録音がbase64への変換後に上限を超えていた。`AVAudioFile` と `AVAudioConverter` で少しずつ読み書きし、AAC・モノラル・16kHz・32kbpsのコピーを `PendingUploads` に作る。`AVAudioFile` は中身で形式を判定するため、拡張子が `.m4a` のWAV等（FR-21）も変換できる。コピーは送信用ファイルを作り終えたら削除し、途中でプロセスが終了した場合は起動時の掃除が回収する
- リクエストのJSONは `.withoutEscapingSlashes` を付けて書き出す。付けないとbase64の「/」が「\/」になり、約1.6%大きくなる
- アップロード用ファイルは転送完了（成功・失敗いずれも）後に `urlSession(_:task:didCompleteWithError:)` 内で削除する。taskIdentifierごとに `pendingFileURLs: [Int: URL]` で保持し、cleanup漏れを防ぐ
- **既知の制約（コードでは回避不可）**：ユーザーがApp Switcherでアプリカードを上にスワイプして完全終了させた場合、iOSはbackground URLSessionの転送を強制キャンセルする（`NSURLErrorCancelledReasonUserForceQuitApplication`）。これはOSの意図的な仕様であり、ホーム画面に戻る・他アプリへの単純な切り替え・画面ロックでは発生しない。`TranscriptionMethodSheetView` のクラウド選択カードに注意書きを表示する（4-3節参照）
- **`pendingTasks` はUserDefaultsに永続化する（コードレビュー🔴1対応）**：`pendingTasks`（taskIdentifier→recordingIdの対応表）はプロセスのメモリ上にしか存在しない。アプリが完全終了した状態で転送が完了すると、新しいプロセスの `pendingTasks` は空になり、どのRecordingへの結果か判別できず結果が握りつぶされる。taskを開始した時点でこの対応表もUserDefaultsに書き出し、`reattachSession()` で読み戻す
- **`PendingUploads` はiCloudバックアップから除外する（コードレビュー🔴4対応・NF-02）**：一時ファイルにはbase64エンコードした音声データが含まれるため、`Documents/recordings/` の音声本体と同様に `isExcludedFromBackup` を設定する
- **起動時に孤立した一時ファイルを掃除する（コードレビュー🟡4対応）**：転送完了イベントが二度と届かなかった場合、`PendingUploads` 内のファイルが残り続ける（`pendingFileURLs` はプロセスをまたいで永続化されないため、精密な削除ができない）。名前がUUIDの通常のファイルで、作成から1時間以上経過したものを孤立とみなして削除する `cleanupOrphanedPendingUploads()` を用意し、アプリ起動時に呼び出す（4-2節参照）
- **録音を削除したら送信を取り消す（FR-12・2026-12-24追加）**：送信はOSに預けてあり、録音を消しても止まらない。`cancelOrphanedUploads(context:)` が、録音がもう無く、まだ送り終えていないタスクを `cancel()` する。削除の成功後と起動時に呼ぶ。IDを指定して止める形にしないのは、削除の直後にアプリが終了した場合も、起動時に同じ処理で拾えるようにするため。送り終えたかどうかは `countOfBytesSent` と `countOfBytesExpectedToSend` で判断する。録音の有無を読めなかったときは取り消さない。取り消しでも `urlSession(_:task:didCompleteWithError:)` が呼ばれるため、送信用ファイルと対応表の片付けは既存の処理が行う
- **`context` をプロパティとして保持しない（コードレビュー🟡2対応）**：以前は `transcribe()` で受け取った `context` をプロパティに保存し、デリゲートコールバック側で使い回していた。書き換え可能な共有状態となり設計上の罠になるため廃止し、`handleSuccess`/`handleFailure` では `PersistenceController.shared.viewContext` を直接参照する。イニシャライザの `testContext` は、テストが本物の保存先に触れないためだけに使う
- **途中で切れた返事は、受け取った分を保存して印を付ける（FR-17・2026-12-27追加）**：`GeminiResponse.wasCutOff`（`finishReason` が `STOP` 以外）なら、`handleSuccess` が文章と一緒に `PartialTranscriptStore` へ印を付ける。Core Dataの形を変えないため、印は `UserDefaults`（`partialTranscripts`）に置く。最後まで届いたとき（オンデバイスの `TranscriptionService.saveResult` も含む）は印を消す。印は保存の前に付け、保存できてから消す。保存に失敗しても、欠けた文章が完成品に見えないようにするため。やり直しも途中で切れたら、今の文章が編集済みか、新しい文章より短くないときは、今の文章を残す
- **文字起こしの失敗は `Recording.failTranscription(_:in:)` で記録する（2026-12-27追加）**：文章がまだなければ `error`、すでにあれば `transcribed` に戻す。やり直しの失敗で `error` にすると、要約の失敗と見分けられず、要約タブに「要約できませんでした」と出るため。オンデバイスとクラウドの両方が使う
- **失敗時は `Recording.lastErrorDetail` に詳細を残す（コードレビュー🟡1対応）**：クラウド文字起こしはViewModelを経由しないため、失敗の詳細（HTTPステータスコード等）が画面に出せなかった。`updateStatus(_:detail:recordingId:context:)` で詳細を保存し、`RecordingDetailView` のエラーの案内に表示する

```swift
import Foundation
import AVFoundation
import CoreData
import UIKit

// MARK: - クラウド文字起こし（FR-17）
//
// background URLSessionを使い、アプリがバックグラウンド・終了状態でも
// Gemini APIへの音声アップロードと結果取得を継続する。
// 音声ファイルはユーザーがFR-16でクラウド方式を明示的に選択した場合のみ送信する（NF-02）。

enum CloudTranscriptionError: Error {
    case apiKeyMissing
    case fileNotFound(String)
    case fileTooLargeForInline  // 軽くしてもmaxInlineAudioBytesを超える
    case requestPreparationFailed

    // Recording.lastErrorDetailに保存する文言
    var detail: String {
        switch self {
        case .apiKeyMissing: return "Gemini APIキーが未設定です。設定画面で入力してください。"
        case .fileNotFound: return "音声ファイルが見つかりません。"
        case .fileTooLargeForInline: return "音声ファイルのサイズが上限を超えています。"
        case .requestPreparationFailed: return "リクエストの作成に失敗しました。"
        }
    }
}

@MainActor
final class CloudTranscriptionService: NSObject, ObservableObject {
    static let shared = CloudTranscriptionService()

    private let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent")!
    // Gemini APIの上限はリクエスト全体で100MB（公式ドキュメントで確認済み：2026-12-23）。
    // base64で4/3倍になるため、変換前の音声は74MBまでとする。
    nonisolated static let maxInlineAudioBytes = 74_000_000

    private let testConfiguration: URLSessionConfiguration?
    private let defaults: UserDefaults
    private let testContext: NSManagedObjectContext?

    private lazy var session: URLSession = {
        let config = testConfiguration
            ?? URLSessionConfiguration.background(withIdentifier: "com.hoshikenta.MPMM.cloudTranscription")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        // FR-17：応答データ・結果保存・イベント配信完了を同じ直列キューで処理する。
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    // taskIdentifier ごとに録音IDとレスポンスデータを紐付ける（デリゲートコールバックはtaskIdentifier単位のため）
    private var pendingTasks: [Int: UUID] = [:]
    private var receivedData: [Int: Data] = [:]
    private var pendingFileURLs: [Int: URL] = [:]

    /// AppDelegate側で保存したcompletionHandler。バックグラウンドイベント処理完了時に呼び出す
    var backgroundCompletionHandler: (() -> Void)?

    // taskIdentifier→recordingIdのマッピングをUserDefaultsに永続化するキー。
    // pendingTasksはプロセスのメモリ上にしか存在しないため、アプリが完全終了した状態で
    // background URLSessionの転送が完了しhandleEventsForBackgroundURLSession経由で
    // 再起動された場合、新しいプロセスのpendingTasksは空になり、どのRecordingへの結果か
    // 判別できず結果が握りつぶされてしまう（NF-06「プロセス終了に対して堅牢」という要件を満たせない）。
    // これを防ぐため、taskを開始した時点でこのマッピングも永続化し、reattachSession()で読み戻す。
    private static let pendingTasksDefaultsKey = "cloudTranscriptionPendingTasks"

    // アプリではsharedだけを使う。引数は、テストが本物の通信・設定・保存先に触れないためのもの。
    init(testConfiguration: URLSessionConfiguration? = nil, defaults: UserDefaults = .standard,
         testContext: NSManagedObjectContext? = nil) {
        self.testConfiguration = testConfiguration
        self.defaults = defaults
        self.testContext = testContext
        super.init()
    }

    /// アプリ起動時に呼び出し、backgroundセッションを再接続する（進行中の転送イベントを受け取れるようにする）
    /// プロセス終了後の再起動でもtaskIdentifier→recordingIdの対応が取れるよう、
    /// UserDefaultsに永続化しておいたマッピングをsession生成前に読み戻す
    func reattachSession() {
        restorePendingTasks()
        _ = session
    }

    private func restorePendingTasks() {
        guard let saved = defaults.dictionary(forKey: Self.pendingTasksDefaultsKey) as? [String: String] else { return }
        for (taskIdKey, recordingIdString) in saved {
            guard let taskId = Int(taskIdKey), let recordingId = UUID(uuidString: recordingIdString) else { continue }
            pendingTasks[taskId] = recordingId
        }
    }

    /// OSが送信を続けている録音のID。起動時の復旧（FR-15）で「中断された処理」と区別するために使う
    func activeRecordingIds() async -> Set<UUID> {
        reattachSession()
        let tasks = await session.allTasks
        return Set(tasks.compactMap { pendingTasks[$0.taskIdentifier] })
    }

    private func persistPendingTasks() {
        let dict = Dictionary(uniqueKeysWithValues: pendingTasks.map { (String($0.key), $0.value.uuidString) })
        defaults.set(dict, forKey: Self.pendingTasksDefaultsKey)
    }

    // MARK: - 削除された録音の送信の取り消し（FR-12）
    // 送信はOSに預けてあり、録音を消しても止まらない。録音がもう無い送信を取り消す。
    // 送り終えた送信は止めない。音声は届いていて取り戻せず、使用量（FR-10）を記録できなくなるため。
    // 送信用ファイルと対応表の片付けは、取り消しでも呼ばれるdidCompleteWithErrorが行う。
    func cancelOrphanedUploads(context: NSManagedObjectContext) async {
        reattachSession()
        for task in await session.allTasks {
            guard let recordingId = pendingTasks[task.taskIdentifier],
                  !Self.isFullySent(sentBytes: task.countOfBytesSent, expectedBytes: task.countOfBytesExpectedToSend),
                  await context.perform({ Recording.wasDeleted(recordingId, in: context) }) else { continue }
            task.cancel()
        }
    }

    nonisolated static func isFullySent(sentBytes: Int64, expectedBytes: Int64) -> Bool {
        expectedBytes > 0 && sentBytes >= expectedBytes
    }

    // アップロード用一時ファイルの保存先。tmpディレクトリはバックグラウンド中に消去される場合があるため使わない
    private static func pendingUploadsDirectory() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PendingUploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // NF-02：音声データ（base64エンコード済み）を含む一時ファイルのため、
        // Documents配下の音声ファイル本体（AudioRecorderService）と同様にiCloud/iTunesバックアップ対象から除外する
        var dirURL = dir
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? dirURL.setResourceValues(resourceValues)
        return dir
    }

    // MARK: - 孤立した一時ファイルの掃除（起動時。コードレビュー🟡4対応）
    // 転送完了イベントが何らかの理由で二度と届かなかった場合、PendingUploads内の
    // 一時ファイルが削除されずに残り続ける可能性がある（pendingFileURLsはプロセスをまたいで
    // 永続化されないため、プロセス再起動をまたいだタスクの完了時は精密な削除ができない）。
    // FR-17：iOSはタスク作成時に本文をOS管理領域へコピーする。
    // ここでは1時間を過ぎたアプリ側の送信用ファイルだけを回収する。
    static func cleanupOrphanedPendingUploads() {
        let dir = pendingUploadsDirectory()
        let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(keys)
        ) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        for file in files {
            guard UUID(uuidString: file.lastPathComponent) != nil,
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let created = values.creationDate, created < cutoff else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - クラウド文字起こし開始（FR-17）
    static var hasAPIKey: Bool {
        KeychainService.load(key: "GeminiAPIKey")?.isEmpty == false
    }

    func transcribe(recordingId: UUID, context: NSManagedObjectContext) async throws {
        guard let apiKey = KeychainService.load(key: "GeminiAPIKey"), !apiKey.isEmpty else {
            throw CloudTranscriptionError.apiKeyMissing
        }

        // NF-06：送信をOSに引き渡すまでの準備中に、画面ロック等で中断されないようにする。
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "MPMM.cloudUploadPreparation") {
            UIApplication.shared.endBackgroundTask(bgTask)
        }
        defer { UIApplication.shared.endBackgroundTask(bgTask) }

        // background URLSessionはHTTP bodyを直接持てないため、一時ファイルに書き出してuploadTask(with:fromFile:)を使う
        // tmpディレクトリではなく永続領域（PendingUploads）に置く（バックグラウンド中の消去を避けるため）
        guard let fileURL = try await prepareUpload(
            recordingId: recordingId, context: context, directory: Self.pendingUploadsDirectory()
        ) else { return }
        startUpload(of: fileURL, recordingId: recordingId, apiKey: apiKey)
    }

    func startUpload(of fileURL: URL, recordingId: UUID, apiKey: String) {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let task = session.uploadTask(with: request, fromFile: fileURL)
        pendingTasks[task.taskIdentifier] = recordingId
        receivedData[task.taskIdentifier] = Data()
        pendingFileURLs[task.taskIdentifier] = fileURL
        persistPendingTasks()
        task.resume()
    }

    // 送信用ファイルを作る。録音が存在しない場合と、準備中に削除された場合はnilを返す（FR-12）。
    // 途中で失敗した場合は必ずstatusを"error"にし、「文字起こし中」のまま残さない。
    func prepareUpload(
        recordingId: UUID, context: NSManagedObjectContext, directory: URL,
        maxAudioBytes: Int = CloudTranscriptionService.maxInlineAudioBytes
    ) async throws -> URL? {
        guard let recording = await Self.fetchRecording(recordingId, context: context) else { return nil }
        let audioPath = recording.audioFilePath ?? ""
        let fileURL = directory.appendingPathComponent(UUID().uuidString)
        updateStatus(.transcribing, recordingId: recordingId, context: context)

        do {
            // 長い録音では音声とbase64の変換に時間がかかるため、メインスレッドの外で行う。
            try await Task.detached(priority: .userInitiated) {
                try Self.writeRequestBody(audioPath: audioPath, to: fileURL, maxAudioBytes: maxAudioBytes)
            }.value
        } catch {
            let failure = error as? CloudTranscriptionError ?? .requestPreparationFailed
            updateStatus(.error, detail: failure.detail, recordingId: recordingId, context: context)
            throw failure
        }

        guard await Self.fetchRecording(recordingId, context: context) != nil else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        return fileURL
    }

    nonisolated private static func writeRequestBody(audioPath: String, to fileURL: URL, maxAudioBytes: Int) throws {
        // 途中でプロセスが終了しても起動時の掃除で回収されるよう、送信用ファイルと同じ場所にUUIDの名前で置く。
        let compactURL = fileURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: compactURL) }

        var uploadPath = audioPath
        if let size = fileSize(atPath: audioPath), size > maxAudioBytes {
            try writeCompactCopy(of: URL(fileURLWithPath: audioPath), to: compactURL)
            uploadPath = compactURL.path
            guard let compactSize = fileSize(atPath: uploadPath), compactSize <= maxAudioBytes else {
                throw CloudTranscriptionError.fileTooLargeForInline
            }
        }
        guard let audioData = FileManager.default.contents(atPath: uploadPath) else {
            throw CloudTranscriptionError.fileNotFound(uploadPath)
        }
        let body: [String: Any] = [
            "contents": [[
                "parts": [
                    ["text": "この音声を一字一句正確に日本語で文字起こししてください。話者の発言以外の説明・注釈は含めないでください。"],
                    ["inline_data": ["mime_type": mimeType(of: audioData), "data": audioData.base64EncodedString()]]
                ]
            ]],
            // 文字起こしは推論不要なタスクのため、thinkingを最小にして出力トークンを抑える。
            // Gemini 3系は thinkingBudget ではなく thinkingLevel で指定する。
            "generationConfig": [
                "thinkingConfig": ["thinkingLevel": "MINIMAL"]
            ]
        ]
        // 「/」を「\/」に置き換えると、base64が約1.6%大きくなり上限の計算と合わなくなる。
        try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
            .write(to: fileURL, options: .atomic)
    }

    nonisolated private static func fileSize(atPath path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int
    }

    // 1チャンネル・16kHz・32kbpsのAACにしたコピーを作る。元のファイルは変更しない。
    // AVAudioFileは中身で形式を判定するため、拡張子が.m4aのWAV等（FR-21）も読める。
    nonisolated private static func writeCompactCopy(of source: URL, to destination: URL) throws {
        let output = try AVAudioFile(forWriting: destination, settings: [
            AVAudioFileTypeKey: kAudioFileM4AType,  // 拡張子のないファイル名でもm4aとして書き出す
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000
        ])
        let reader = try AudioChunkReader(url: source)
        guard let converter = AVAudioConverter(from: reader.format, to: output.processingFormat),
              let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 32_768) else {
            throw CloudTranscriptionError.requestPreparationFailed
        }
        converter.downmix = true

        var status = AVAudioConverterOutputStatus.haveData
        while status == .haveData {
            try autoreleasepool {
                var conversionError: NSError?
                status = converter.convert(to: buffer, error: &conversionError) { _, inputStatus in
                    reader.next(inputStatus)
                }
                if let error = reader.error ?? conversionError { throw error }
                if buffer.frameLength > 0 { try output.write(from: buffer) }
            }
        }
        guard status == .endOfStream else { throw CloudTranscriptionError.requestPreparationFailed }
    }

    // FR-21：共有で取り込んだ音声は中身がWAV等でも拡張子が.m4aになるため、先頭バイトで形式を判定する。
    nonisolated static func mimeType(of audio: Data) -> String {
        let head = [UInt8](audio.prefix(4))
        if head.starts(with: Array("RIFF".utf8)) { return "audio/wav" }
        if head.starts(with: Array("FORM".utf8)) { return "audio/aiff" }
        if head.starts(with: Array("ID3".utf8)) { return "audio/mp3" }
        if head.count >= 2, head[0] == 0xFF, head[1] & 0xE0 == 0xE0 {
            // 同期ワードに続くlayerが0ならADTS形式のAAC、それ以外はMP3。
            return head[1] & 0x06 == 0 ? "audio/aac" : "audio/mp3"
        }
        return "audio/mp4"
    }

    private static func fetchRecording(_ recordingId: UUID, context: NSManagedObjectContext) async -> Recording? {
        await context.perform {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
            req.fetchLimit = 1
            return try? context.fetch(req).first
        }
    }

    // detailを指定した場合はRecording.lastErrorDetailに保存する（コードレビュー🟡1対応）。
    // 指定しない場合（既定値nil）はエラー以外の状態への遷移とみなし、前回のエラー詳細をクリアする
    private func updateStatus(_ status: RecordingStatus, detail: String? = nil, recordingId: UUID, context: NSManagedObjectContext) {
        context.performAndWait {
            guard let recording = self.fetchRecordingSync(recordingId, context: context) else { return }
            if status == .error, let detail {
                recording.failTranscription(detail, in: context)
            } else {
                recording.status = status.rawValue
                recording.lastErrorDetail = detail
            }
            do {
                try context.save()
            } catch {
                print("[FR-17] Failed to save transcription status")
            }
        }
    }

    private func fetchRecordingSync(_ recordingId: UUID, context: NSManagedObjectContext) -> Recording? {
        let req = NSFetchRequest<Recording>(entityName: "Recording")
        req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
        req.fetchLimit = 1
        return try? context.fetch(req).first
    }

    // MARK: - レスポンス保存（成功時）
    // 自動要約の連鎖判定（FR-18参照）：アプリが実際にフォアグラウンドで動作中（.active）の場合のみ
    // ここで連鎖実行する（SummarizationService側にbeginBackgroundTaskがあるため画面ロック程度には耐える）。
    // バックグラウンド起動された処理中（.background/.inactive）の場合は連鎖せず、アプリが前面に戻ったときのFR-18に委ねる。
    // 理由：background URLSessionの転送完了イベントはアプリプロセスが再起動直後・短時間しか
    // 生存できない状態のことがあり、そこから複数回のGemini呼び出しを伴う要約を連鎖させるのはリスクが高い
    private func handleSuccess(recordingId: UUID, text: String, wasCutOff: Bool) {
        // 単一のcontextしか使わないアプリのため、シングルトンのcontextプロパティで
        // 呼び出し間を跨いで受け渡すのではなく、都度PersistenceController.sharedを直接参照する
        // （コードレビュー🟡2対応：複数コンテキストが同時に走った場合の設計上の罠を解消）
        let context = testContext ?? PersistenceController.shared.viewContext
        let saved = context.performAndWait {
            guard let recording = self.fetchRecordingSync(recordingId, context: context) else { return false }
            let existing = Transcription.fetch(for: recordingId, context: context)
            let partialTranscripts = PartialTranscriptStore(defaults: self.defaults)
            // やり直しも途中で切れたら、長い方を残す。手で直した文章は、短くても置き換えない。
            if wasCutOff, let existing, let current = existing.text, !current.isEmpty,
               existing.isEdited || text.count <= current.count {
                recording.failTranscription("やり直しも途中で切れました。オンデバイスも選べます。", in: context)
                do { try context.save() } catch { print("[FR-17] Failed to save transcription status") }
                return false
            }
            if let existing {
                existing.text = text
                existing.isEdited = false
                existing.createdAt = Date()
            } else {
                let t = Transcription(context: context)
                t.id = UUID()
                t.recordingId = recordingId
                t.text = text
                t.createdAt = Date()
                t.isEdited = false
            }
            recording.status = RecordingStatus.transcribed.rawValue
            recording.lastErrorDetail = nil
            // 印は保存の前に付け、保存できてから消す。途中で失敗しても、欠けた文章が完成品に見えないようにする。
            if wasCutOff { partialTranscripts.set(true, for: recordingId) }
            do {
                try context.save()
                if !wasCutOff { partialTranscripts.set(false, for: recordingId) }
                return true
            } catch {
                print("[FR-17] Failed to save transcription result")
                return false
            }
        }

        guard saved else { return }
        // 前面にあるか・自動要約が有効かは呼び出し先で確かめる。二重の要約を防ぐため、直接SummarizationServiceを呼ばない。
        Task {
            await AutoSummarizeService.summarizePendingTranscriptions(context: context)
        }
    }

    private func handleFailure(recordingId: UUID, detail: String) {
        let context = testContext ?? PersistenceController.shared.viewContext
        updateStatus(.error, detail: detail, recordingId: recordingId, context: context)
    }
}

// 長い録音を一度にメモリへ載せず、AVAudioConverterへ少しずつ渡す（FR-17）。
// convertの呼び出し中に、同じスレッドからだけ使われる。
private final class AudioChunkReader: @unchecked Sendable {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    private(set) var error: Error?
    var format: AVAudioFormat { file.processingFormat }

    init(url: URL) throws {
        file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768) else {
            throw CloudTranscriptionError.requestPreparationFailed
        }
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        do {
            if file.framePosition < file.length {
                try file.read(into: buffer)
                if buffer.frameLength > 0 {
                    status.pointee = .haveData
                    return buffer
                }
            }
        } catch {
            self.error = error
        }
        status.pointee = .endOfStream
        return nil
    }
}

// MARK: - URLSessionDataDelegate / URLSessionTaskDelegate

extension CloudTranscriptionService: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated {
            receivedData[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            let taskId = task.taskIdentifier
            guard let recordingId = pendingTasks[taskId] else { return }
            defer {
                pendingTasks[taskId] = nil
                receivedData[taskId] = nil
                if let fileURL = pendingFileURLs[taskId] {
                    try? FileManager.default.removeItem(at: fileURL)
                    pendingFileURLs[taskId] = nil
                }
                persistPendingTasks()
            }

            let statusCode = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            if error != nil {
                print("[Gemini Audio Error]: statusCode=\(statusCode)")
                handleFailure(recordingId: recordingId, detail: "クラウド文字起こしに失敗しました。もう一度試してください。")
                return
            }
            guard statusCode == 200, let data = receivedData[taskId] else {
                print("[Gemini Audio Error]: statusCode=\(statusCode)")
                handleFailure(recordingId: recordingId, detail: "クラウド文字起こしに失敗しました（エラーコード: \(statusCode)）。もう一度試してください。")
                return
            }
            do {
                let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
                // FR-10：結果が空でも課金されるため、使用量は本文の確認より先に記録する。
                if let usage = decoded.usageMetadata {
                    UsageTracker.shared.record(
                        inputTokens: usage.promptTokenCount ?? 0,
                        outputTokens: usage.billedOutputTokens
                    )
                }
                guard let text = decoded.firstText else {
                    handleFailure(recordingId: recordingId, detail: "クラウド文字起こしの結果を取得できませんでした。もう一度試してください。")
                    return
                }
                handleSuccess(recordingId: recordingId, text: text, wasCutOff: decoded.wasCutOff)
            } catch {
                print("[Gemini Audio Parse Error]: statusCode=\(statusCode)")
                handleFailure(recordingId: recordingId, detail: "クラウド文字起こしの結果を取得できませんでした。もう一度試してください。")
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            let completionHandler = backgroundCompletionHandler
            backgroundCompletionHandler = nil
            completionHandler?()
        }
    }
}
```

> **✅ スパイクテスト検証済み（2026-07-13）：** `mime_type: "audio/mp4"` でm4aファイルが正しく解析され、日本語文字起こしが返ることをcurlでの実地テストで確認済み。また `thinkingConfig.thinkingBudget: 0` を指定するとthinking無効化により消費トークンが約40%削減され（同一音声で364→219トークン）、精度への悪影響もないことも確認済み（当時のモデルは `gemini-2.5-flash`）。
>
> **2026-12-23の変更：** モデルを `gemini-3.5-flash-lite` に変え、指定を `thinkingLevel: "MINIMAL"` にした。新しいモデルと指定での実地テストは未実施。

---

### 2-6-1. AutoSummarizeService.swift（FR-18）

`Services/AutoSummarizeService.swift` に定義する。アプリ起動時・前面に戻ったとき・前面でクラウド文字起こし（FR-17）が終わったとき・詳細画面からのオンデバイス文字起こし（FR-04）が終わったときに呼ばれ、まだ要約されていない録音を1件ずつ要約する。RecordingRecoveryService（FR-15）とは目的が異なる（FR-15は状態を戻すだけ・本サービスは実際にFR-05を実行する）ため、別ファイルとして分離する。

- 前面にある間だけ始める。ロック中や他のアプリの使用中に始めると途中でプロセスが止まって失敗し得るうえ、ロック中はKeychainのAPIキーを読めない
- `CloudTranscriptionService.handleSuccess` も本サービスを呼ぶ。`SummarizationService` を直接呼ぶと、同じ録音の二重の要約と並列実行が起こり得る
- 途中までの文字起こし（`PartialTranscriptStore`）は選ばない。欠けた文章に、知らないうちに料金をかけないため

```swift
import CoreData
import UIKit

// MARK: - 文字起こし完了後の自動要約（FR-18）
//
// "transcribed" かつ未要約の録音を、アプリが前面にある間に1件ずつ要約する。
// 起動時・アプリが前面に戻ったとき・前面でクラウド文字起こしが終わったとき・
// 詳細画面からのオンデバイス文字起こしが終わったときに呼ばれる。
// 前面にない間は始めない。途中でプロセスが止まって失敗し得るうえ、ロック中はAPIキーも読めない。

@MainActor
enum AutoSummarizeService {
    /// 起動時の復旧（FR-15）が終わるまでは始めない。復旧が「要約中」の録音を中断とみなして戻すため。
    static var didFinishLaunchRecovery = false
    private static var isRunning = false

    static func summarizePendingTranscriptions(
        context: NSManagedObjectContext,
        partialTranscripts: PartialTranscriptStore = .init(),
        canStart: @MainActor () -> Bool = {
            didFinishLaunchRecovery && UIApplication.shared.applicationState == .active
        },
        summarize: @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await SummarizationService.shared.summarize(recordingId: $0, context: $1)
        }
    ) async {
        // 実行中の処理が1件ごとに一覧を取り直すため、重ねて始めなくても後から増えた録音を拾える。
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        // APIキーを読めなかった録音は "transcribed" のまま残る。同じ回では繰り返さず、次に呼ばれたときに試す。
        var attempted: Set<UUID> = []
        while isEnabled, canStart(), let id = nextPendingId(excluding: attempted, partialTranscripts: partialTranscripts, context: context) {
            attempted.insert(id)
            try? await summarize(id, context)
        }
    }

    private static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "autoSummarize") as? Bool ?? true
    }

    private static func nextPendingId(
        excluding attempted: Set<UUID>, partialTranscripts: PartialTranscriptStore, context: NSManagedObjectContext
    ) -> UUID? {
        context.performAndWait {
            let req = NSFetchRequest<Recording>(entityName: "Recording")
            req.predicate = NSPredicate(format: "status == %@", RecordingStatus.transcribed.rawValue)
            let recordings = (try? context.fetch(req)) ?? []
            return recordings.lazy.compactMap(\.id).first {
                !attempted.contains($0) && !partialTranscripts.contains($0)
                    && Summary.fetch(for: $0, context: context)?.text?.isEmpty != false
            }
        }
    }
}
```

---

### 2-5. SummarizationService.swift

`SummarizationService` クラスは `@MainActor` である（Core Data操作は加えて `context.perform` でもスレッド安全性を確保している）。

#### 設計の要点

- **`@MainActor` にした理由（コードレビュー🔴2対応・2026-08-01）**：`beginBackgroundTask` の `expirationHandler` と `defer` の両方から同じ `bgTask` 変数を捕捉する必要があり、非MainActor関数内では Swift 6 の並行性チェックで「reference to captured var in concurrently-executing code」となりビルドが通らない。`TranscriptionService.swift` と同じ捕捉パターンに揃えるため、クラス全体を `@MainActor` にした
- **`expirationHandler` は必ず指定する（コードレビュー🔴2対応）**：以前は省略（nil）していた。Apple公式ドキュメントでは `beginBackgroundTask` は必ず `endBackgroundTask` と対にする必要があり、怠るとwatchdogによってアプリごと強制終了される（バックグラウンドタスク不具合の最大要因とされている）。猶予切れ時に自前で `endBackgroundTask` を呼ぶハンドラを渡す
- **形式は送る直前に `SummaryFormatStore().format(for: recordingId)` で読む**：要約を始める入口は3つ（録音停止直後・SCR-02・`AutoSummarizeService`）あるが、どれも `summarize(recordingId:)` を通るため、読み取りはここだけで済む
- **作り直しに失敗したら今の要約を残す**：Summaryがすでにあるときは `status` を `summarized` に戻し、`lastErrorDetail` に理由を残す。SCR-02は、要約の上に案内を出す（画面を離れている間の失敗も伝わる）
- **途中で切れた返事は `truncated` として失敗にする（FR-05 エラー⑥・2026-12-27追加）**：`callGemini` が `GeminiResponse.wasCutOff` を見て、文章を返さずに投げる。分割した要約では、`makeSummary` がそこで終わるため残りを送らない。使用量は、この確認より先に記録する
- **HTTP 429 は `quotaExhausted` として区別する**：APIクレジット枯渇はユーザーの取るべき行動（残高確認）が他のHTTPエラーと異なるため、専用のエラーケースにして専用文言を出す（FR-05 エラー⑤）
- **失敗時は `Recording.lastErrorDetail` に詳細を残す（コードレビュー🟡1対応）**：`AutoSummarizeService`（FR-18）経由のバックグラウンド要約はViewModelを経由しないため、失敗の詳細が画面に出せなかった。`detailMessage(for:)` で `SummarizationError` を文言に変換し、`updateStatus(_:detail:...)` で保存する。成功時は `nil` にクリアする

```swift
import Foundation
import CoreData
import UIKit

// MARK: - Gemini API 型定義

struct GeminiRequest: Encodable {
    struct Content: Encodable {
        struct Part: Encodable {
            let text: String
        }
        let parts: [Part]
    }
    let contents: [Content]
}

struct GeminiResponse: Decodable {
    struct Candidate: Decodable {
        struct Content: Decodable {
            struct Part: Decodable {
                let text: String
            }
            let parts: [Part]?
        }
        let content: Content?       // 途中で止められた返事には、文章がないことがある
        let finishReason: String?
    }
    struct UsageMetadata: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let thoughtsTokenCount: Int?

        // FR-10：思考トークンは candidatesTokenCount に含まれず、出力の単価で請求される。
        var billedOutputTokens: Int { (candidatesTokenCount ?? 0) + (thoughtsTokenCount ?? 0) }
    }
    let candidates: [Candidate]?  // 送った文章が断られた返事には、候補がない
    let usageMetadata: UsageMetadata?

    // 空の本文を「文字起こし済み」「要約済み」として保存しないよう、空文字はnilとして扱う
    var firstText: String? {
        let text = candidates?.first?.content?.parts?.first?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    // STOP以外の理由は後から増えることがあるため、名前を並べずに「STOPではない」で見分ける
    var wasCutOff: Bool {
        guard let reason = candidates?.first?.finishReason else { return false }
        return reason != "STOP"
    }
}

// MARK: - エラー定義

enum SummarizationError: Error {
    case truncated
    case apiKeyMissing
    case emptyTranscription
    case quotaExhausted
    case httpError(Int)
    case parseFailed(Error)
    case networkError(Error)
}

// MARK: - サービス

@MainActor
class SummarizationService {
    static let shared = SummarizationService()
    private init() {}

    private let endpoint = "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent"
    private let chunkSize = 30_000

    // MARK: - 要約実行（FR-05）
    func summarize(recordingId: UUID, context: NSManagedObjectContext) async throws {
        guard let apiKey = KeychainService.load(key: "GeminiAPIKey"), !apiKey.isEmpty else {
            throw SummarizationError.apiKeyMissing
        }

        let transcriptionText: String = await context.perform {
            Transcription.fetch(for: recordingId, context: context)?.text ?? ""
        }
        guard !transcriptionText.isEmpty else {
            throw SummarizationError.emptyTranscription
        }

        // バックグラウンド実行猶予を確保する（画面ロック・軽い背景化への耐性。NF-06）
        // expirationHandlerは必ず指定し、猶予切れ時に自前でendBackgroundTaskを呼ぶ
        // （Apple公式ドキュメント：beginBackgroundTaskは呼んだら必ずendBackgroundTaskで対にする必要があり、
        // 怠るとwatchdogによってアプリごと強制終了される「バックグラウンドタスク不具合の最大要因」とされている。
        // TranscriptionService.swift の bgTask 実装と同じパターンに揃える。
        // このクラスを@MainActorにしたのは、この一貫したbgTask捕捉パターンをTranscriptionService.swiftと
        // 同様にSwift 6の並行性チェックに通すため（非MainActor関数内でvarをexpirationHandler・deferの
        // 両方から捕捉すると「reference to captured var in concurrently-executing code」となりビルドが通らない）
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "MPMM.summarization") {
            UIApplication.shared.endBackgroundTask(bgTask)
        }
        defer {
            UIApplication.shared.endBackgroundTask(bgTask)
        }

        await updateStatus(.summarizing, recordingId: recordingId, context: context)

        let format = SummaryFormatStore().format(for: recordingId)
        do {
            let summaryText: String
            if transcriptionText.count <= chunkSize {
                summaryText = try await callGemini(prompt: format.prompt(for: transcriptionText), apiKey: apiKey)
            } else {
                let chunks = stride(from: 0, to: transcriptionText.count, by: chunkSize).map { offset -> String in
                    let start = transcriptionText.index(transcriptionText.startIndex, offsetBy: offset)
                    let end = transcriptionText.index(start, offsetBy: min(chunkSize, transcriptionText.count - offset))
                    return String(transcriptionText[start..<end])
                }
                let recordingExists = { await context.perform { !Recording.wasDeleted(recordingId, in: context) } }
                var partialSummaries: [String] = []
                for chunk in chunks {
                    // FR-12：途中で録音が削除されたら、残りを送らない（まとめの1回の前でも同じ確認をする）
                    guard await recordingExists() else { return }
                    let partial = try await callGemini(prompt: format.prompt(for: chunk), apiKey: apiKey)
                    partialSummaries.append(partial)
                }
                guard await recordingExists() else { return }
                summaryText = try await callGemini(
                    prompt: format.mergePrompt(partialSummaries.joined(separator: "\n\n---\n\n")),
                    apiKey: apiKey
                )
            }

            await context.perform {
                guard let recording = self.fetchRecording(recordingId, context: context) else { return }
                if let existing = Summary.fetch(for: recordingId, context: context) {
                    existing.text = summaryText
                    existing.createdAt = Date()
                } else {
                    let s = Summary(context: context)
                    s.id = UUID()
                    s.recordingId = recordingId
                    s.text = summaryText
                    s.createdAt = Date()
                }
                recording.status = RecordingStatus.summarized.rawValue
                recording.lastErrorDetail = nil
                try? context.save()
            }
        } catch let error as SummarizationError {
            await recordFailure(Self.detailMessage(for: error), recordingId: recordingId, context: context)
            throw error
        } catch {
            await recordFailure("ネットワーク接続を確認し、もう一度試してください。", recordingId: recordingId, context: context)
            throw SummarizationError.networkError(error)
        }
    }

    // 作り直しの失敗では、今の要約をそのまま読めるよう summarized に戻す。理由は残し、SCR-02で伝える
    private func recordFailure(_ detail: String, recordingId: UUID, context: NSManagedObjectContext) async {
        let hasSummary = await context.perform { Summary.fetch(for: recordingId, context: context)?.text?.isEmpty == false }
        await updateStatus(hasSummary ? .summarized : .error, detail: detail, recordingId: recordingId, context: context)
    }

    // コードレビュー🟡1対応：バックグラウンド経由（AutoSummarizeService等）で失敗した場合も
    // Recording.lastErrorDetailに詳細を残し、RecordingDetailViewのフォールバック表示で使えるようにする
    private static func detailMessage(for error: SummarizationError) -> String {
        switch error {
        case .apiKeyMissing: return "Gemini APIキーが未設定です。設定画面で入力してください。"
        case .httpError(let code): return "要約に失敗しました（エラーコード: \(code)）。もう一度試してください。"
        case .parseFailed: return "要約の取得に失敗しました。もう一度試してください。"
        case .truncated: return SummaryDetailError.truncated.message
        case .emptyTranscription: return "文字起こし結果がありません。先に文字起こしを実行してください。"
        case .quotaExhausted: return "APIのクレジットが不足しています。Google AI Studioで残高を確認してください。"
        case .networkError: return "ネットワーク接続を確認し、もう一度試してください。"
        }
    }

    // MARK: - Gemini API 呼び出し
    // sessionは、テストが本物の通信をしないためのもの
    func callGemini(prompt: String, apiKey: String, session: URLSession = .shared) async throws -> String {
        guard let url = URL(string: endpoint) else {
            throw SummarizationError.httpError(0)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = GeminiRequest(contents: [.init(parts: [.init(text: prompt)])])
        request.httpBody = try? JSONEncoder().encode(body)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SummarizationError.networkError(error)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else {
            print("[Gemini API Error]: statusCode=\(statusCode)")
            if statusCode == 429 { throw SummarizationError.quotaExhausted }
            throw SummarizationError.httpError(statusCode)
        }

        do {
            let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
            // FR-10：結果が空でも、途中で切れても課金されるため、使用量は本文の確認より先に記録する
            if let usage = decoded.usageMetadata {
                UsageTracker.shared.record(
                    inputTokens: usage.promptTokenCount ?? 0,
                    outputTokens: usage.billedOutputTokens
                )
            }
            guard !decoded.wasCutOff else { throw SummarizationError.truncated }
            guard let text = decoded.firstText else {
                throw SummarizationError.parseFailed(
                    NSError(domain: "Gemini", code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "candidates[0].content.parts[0].text が存在しない、または空"])
                )
            }
            return text
        } catch let error as SummarizationError {
            throw error
        } catch {
            print("[Gemini Parse Error]: statusCode=\(statusCode)")
            throw SummarizationError.parseFailed(error)
        }
    }

    // MARK: - プロンプト
    // 指示文は SummaryFormat.prompt(for:) と mergePrompt(_:)（Models/SummaryFormat.swift）にある

    // MARK: - ヘルパー
    // detailを指定した場合はRecording.lastErrorDetailに保存する（コードレビュー🟡1対応）。
    // 指定しない場合（既定値nil）はエラー以外の状態への遷移とみなし、前回のエラー詳細をクリアする
    private func updateStatus(_ status: RecordingStatus, detail: String? = nil, recordingId: UUID, context: NSManagedObjectContext) async {
        await context.perform {
            guard let recording = self.fetchRecording(recordingId, context: context) else { return }
            recording.status = status.rawValue
            recording.lastErrorDetail = detail
            try? context.save()
        }
    }

    private func fetchRecording(_ recordingId: UUID, context: NSManagedObjectContext) -> Recording? {
        let req = NSFetchRequest<Recording>(entityName: "Recording")
        req.predicate = NSPredicate(format: "id == %@", recordingId as CVarArg)
        req.fetchLimit = 1
        return try? context.fetch(req).first
    }
}
```

---

## 3. ViewModel 定義

### 3-1. RecordingViewModel.swift（SCR-03 用）

```swift
import SwiftUI
import CoreData

@MainActor
class RecordingViewModel: ObservableObject {
    @Published var elapsedSeconds: Int = 0
    @Published var isRecording: Bool = false
    @Published var isPaused: Bool = false
    // 直近の音量。右端が最新で、左へ流れる（FR-01）
    static let levelCount = 48
    @Published var waveformLevels: [Float] = Array(repeating: 0, count: levelCount)
    @Published var error: RecordingViewError? = nil

    private let recorderService = AudioRecorderService()
    private var currentRecording: Recording?
    private var elapsedTimer: Timer?
    private var waveTimer: Timer?

    // MARK: - 録音開始（FR-01）
    func startRecording(context: NSManagedObjectContext) async {
        let permitted = await recorderService.requestPermission()
        guard permitted else {
            error = .permissionDenied
            return
        }
        do {
            currentRecording = try await recorderService.startRecording(context: context)
            isRecording = true
            startTimers()
        } catch {
            self.error = .startFailed(error)
        }
    }

    // MARK: - 録音停止（FR-02）
    // 戻り値：自動文字起こしが必要かどうか（autoTranscribe の値）
    func stopRecording(context: NSManagedObjectContext) async -> Bool {
        stopTimers()
        isRecording = false

        guard let recording = currentRecording,
              let recordingId = recording.id else { return false }

        do {
            let duration = try recorderService.stopRecording()
            if duration <= 0 {
                // 録音データなし → Recording と ファイルを削除
                await context.perform {
                    if let filePath = recording.filePath {
                        try? FileManager.default.removeItem(atPath: filePath)
                    }
                    context.delete(recording)
                    try? context.save()
                }
                error = .durationZero
                return false
            }
            // duration 更新
            await context.perform {
                recording.duration = duration
                recording.status = RecordingStatus.idle.rawValue
                try? context.save()
            }
            // autoTranscribe 確認
            let autoTranscribe = UserDefaults.standard.object(forKey: "autoTranscribe") as? Bool ?? true
            if autoTranscribe {
                isTranscribing = true
                do {
                    try await TranscriptionService.shared.transcribe(recordingId: recordingId, context: context)
                } catch {
                    print("[WhisperKit Error]: \(error.localizedDescription)")
                }
                isTranscribing = false
            }
            return autoTranscribe
        } catch {
            self.error = .stopFailed(error)
            return false
        }
    }

    // MARK: - 録音一時停止（FR-13）
    func pauseRecording() {
        recorderService.pauseRecording()
        isPaused = true
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        // 波形はそのまま止める
    }

    // MARK: - 録音再開（FR-13）
    func resumeRecording() {
        recorderService.resumeRecording()
        isPaused = false
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.elapsedSeconds += 1
        }
    }

    func currentRecordingId() -> UUID? { currentRecording?.id }

    // MARK: - タイマー
    private func startTimers() {
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.elapsedSeconds += 1
        }
        waveTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.appendLevel()
        }
    }

    func appendLevel() {
        guard isRecording, !isPaused else { return }
        waveformLevels = waveformLevels.dropFirst() + [Self.waveLevel(recorderService.currentAveragePower())]
    }

    // 静かな部屋の雑音（-45dB以下）は0にし、声が入っているかを見分けられるようにする
    static func waveLevel(_ level: Float) -> Float { max(0, (level - 0.25) / 0.75) }

    // MARK: - 停止直後の名前（FR-14）
    // 空なら変えない。いま録音したものだけを変える
    func namePendingRecording(_ name: String, context: NSManagedObjectContext)
    // 最近付けた名前。重なりと、名前を付けていない録音を除く
    static func recentNames(context: NSManagedObjectContext, limit: Int = 3) -> [String]

    private func stopTimers() {
        elapsedTimer?.invalidate(); elapsedTimer = nil
        waveTimer?.invalidate(); waveTimer = nil
    }
}

enum RecordingViewError: LocalizedError {
    case permissionDenied
    case startFailed(Error)
    case stopFailed(Error)
    case durationZero

    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "マイクの使用が許可されていません"
        case .startFailed: return "録音の開始に失敗しました"
        case .stopFailed: return "録音の停止に失敗しました"
        case .durationZero: return "録音データがありません"
        }
    }
}
```

---

### 3-2. RecordingDetailViewModel.swift（SCR-02 用）

```swift
import SwiftUI
import CoreData
import Combine

// PlaybackViewModel（FR-06）は、下の「再生の状態」を参照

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
    @Published var showAPIKeyAlert: Bool = false

    private let transcribeOnDevice: @MainActor (UUID, NSManagedObjectContext) async throws -> Void
    private let autoSummarize: @MainActor (NSManagedObjectContext) async -> Void
    private let summarize: @MainActor (UUID, NSManagedObjectContext) async throws -> Void

    init(
        transcribeOnDevice: @escaping @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await TranscriptionService.shared.transcribe(recordingId: $0, context: $1)
        },
        autoSummarize: @escaping @MainActor (NSManagedObjectContext) async -> Void = {
            await AutoSummarizeService.summarizePendingTranscriptions(context: $0)
        },
        summarize: @escaping @MainActor (UUID, NSManagedObjectContext) async throws -> Void = {
            try await SummarizationService.shared.summarize(recordingId: $0, context: $1)
        }
    ) {
        self.transcribeOnDevice = transcribeOnDevice
        self.autoSummarize = autoSummarize
        self.summarize = summarize
    }

    // MARK: - 文字起こし方式選択（FR-16）
    func presentMethodSheet() {
        showMethodSheet = true
    }

    // MARK: - 文字起こし（FR-04 / FR-17）
    func startTranscription(method: TranscriptionMethod, recordingId: UUID, context: NSManagedObjectContext) async {
        transcriptionError = nil
        summaryError = nil  // 前の文章の要約の失敗。残すと、やり直しの後も要約タブに出続ける。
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
```

---

#### 再生の状態（FR-06）

`PlaybackViewModel`（同じファイル）が `AudioPlayerService` を持ち、再生中かどうかと再生位置を公開する。`PlaybackBar` と `TranscriptEditorView` だけが監視する。

```swift
@MainActor
final class PlaybackViewModel: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var position: Double = 0   // 0〜1
    @Published private(set) var loadError = false

    func load(filePath: String)
    func toggle()
    func stop()
    func seek(to position: Double)
    func skip(_ seconds: Double) { seek(to: Self.position(after: seconds, from: service.currentTime, duration: service.duration)) }

    // 先頭より前、末尾より後ろには出ない
    nonisolated static func position(after seconds: Double, from current: Double, duration: Double) -> Double {
        duration > 0 ? min(max((current + seconds) / duration, 0), 1) : 0
    }
}
```

### 3-3. TranscriptionEstimator.swift（NF-08・FR-16の推定表示用）

`Services/TranscriptionEstimator.swift` に定義する。オンデバイス処理時間の実測記録と、FR-16シートに表示する推定時間・推定費用の算出を担う。

```swift
import Foundation

struct OnDeviceSample: Codable {
    let durationSeconds: Double
    let elapsedSeconds: Double
}

enum TranscriptionEstimator {
    private static let sampleKey = "onDeviceTranscriptionSamples"
    private static let maxSamples = 5

    // MARK: - 実測記録（TranscriptionService.transcribe() 完了時に呼ぶ）
    static func recordOnDeviceSample(durationSeconds: Double, elapsedSeconds: Double) {
        var samples = loadSamples()
        samples.append(OnDeviceSample(durationSeconds: durationSeconds, elapsedSeconds: elapsedSeconds))
        if samples.count > maxSamples {
            samples.removeFirst(samples.count - maxSamples)
        }
        saveSamples(samples)
    }

    // MARK: - オンデバイス推定時間（秒）。記録がない場合は nil（「未計測」表示に使う）
    static func estimateOnDeviceSeconds(forDurationSeconds duration: Double) -> Double? {
        let samples = loadSamples()
        guard !samples.isEmpty else { return nil }
        let ratios = samples.map { $0.elapsedSeconds / max($0.durationSeconds, 1) }
        let averageRatio = ratios.reduce(0, +) / Double(ratios.count)
        return duration * averageRatio
    }

    // MARK: - クラウド概算費用（円）。FR-16の算出式
    static func estimateCloudCostJPY(forDurationSeconds duration: Double) -> Double {
        let inputTokens = duration * 32
        let inputCostUSD = inputTokens / 1_000_000 * 0.30
        let outputTokensPerMinute = 233.0
        let outputTokens = (duration / 60) * outputTokensPerMinute
        let outputCostUSD = outputTokens / 1_000_000 * 2.50
        return (inputCostUSD + outputCostUSD) * 160
    }

    private static func loadSamples() -> [OnDeviceSample] {
        guard let data = UserDefaults.standard.data(forKey: sampleKey),
              let samples = try? JSONDecoder().decode([OnDeviceSample].self, from: data) else {
            return []
        }
        return samples
    }

    private static func saveSamples(_ samples: [OnDeviceSample]) {
        guard let data = try? JSONEncoder().encode(samples) else { return }
        UserDefaults.standard.set(data, forKey: sampleKey)
    }
}
```

### 3-4. TranscriptionMethodSheet 用の状態（FR-16）

`RecordingDetailViewModel`（および`RecordingViewModel`）に以下を追加する。シート自体は独立した `TranscriptionMethodSheetView.swift`（Views/）として実装し、`recordingId` と `durationSeconds` を受け取って表示する。

```swift
// RecordingDetailViewModel.swift への追加
@Published var showMethodSheet = false

func presentMethodSheet() {
    showMethodSheet = true
}

func startTranscription(method: TranscriptionMethod, recordingId: UUID, context: NSManagedObjectContext) async {
    showMethodSheet = false
    switch method {
    case .onDevice:
        try? await TranscriptionService.shared.transcribe(recordingId: recordingId, context: context)
    case .cloud:
        try? await CloudTranscriptionService.shared.transcribe(recordingId: recordingId, context: context)
    }
}

enum TranscriptionMethod {
    case onDevice
    case cloud
}
```

カードの文言は、画面とテストで同じものを使うため `TranscriptionMethodCard`（`TranscriptionMethodSheetView.swift`）にまとめる。

```swift
struct TranscriptionMethodCard {
    let title: String, time: String, cost: String, notes: [Note], button: String
    static func onDevice(time: String, autoSummarize: Bool) -> Self
    static func cloud(cost: String, autoSummarize: Bool) -> Self
}
```

録音停止直後は、`name: Binding<String>` と `recentNames` を渡して名前の欄を出す（FR-14）。保存はシートの `onDismiss` で1回だけ行う。

`isFirstCloudUse` の判定は `UserDefaults.standard.bool(forKey: "hasUsedCloudTranscription")` で行い、クラウド方式の初回実行完了時に `true` をセットする。

---

## 4. View 変更点（モック → 本実装）

### 4-1. 変更が必要なファイルと変更内容

| ファイル | 変更内容 |
|---|---|
| `MPMMApp.swift` | `TranscriptionService.shared.initialize()` を `.task {}` で呼び出す。`@Environment(\.managedObjectContext)` を ContentView に渡す |
| `RecordingListView.swift` | `@State var recordings = MockData.recordings` → `@FetchRequest` に変更。`MockRecording` → `Recording`。日付の見出しと名前の検索（FR-03） |
| `RecordingDetailView.swift` | `RecordingDetailViewModel` を `@StateObject` で保持。要約表示に `import MarkdownUI` + `Markdown(text)` を使用（SPM: swift-markdown-ui）。Core Data から Transcription・Summary を `.fetch()` で取得 |
| `RecordingView.swift` | `RecordingViewModel` を `@StateObject` で保持。`onSave` クロージャを削除し、ViewModel 経由で Core Data 保存。FR-01 エラー① のアラートで「設定を開く」ボタン → `UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)` を呼び出す |
| `SettingsView.swift` | `UserDefaults` 読み書きを実際の API に変更。`KeychainService.save/load` でAPIキーを保存 |

---

### 4-2. MPMMApp.swift（本実装版）

ウィジェット起動の通知には `@State` Bindingではなく `NotificationCenter` 経由のpub/sub方式（`.mpmmStartRecording`）を採用している。`ContentView` を経由せず `RecordingListView` が直接 `onReceive` で購読するため、Binding経由でのバケツリレーが不要になる（`Core/Notifications.swift` 参照）。
`init()` では `MPMMTheme.applyGlobalAppearance()`（グローバル外観）と `RecordingSyncService.shared.activateSession()`（Apple Watchからのファイル転送受信を有効化・FR-20・保留中）を呼び出す。
`init()` では `RecordingRecoveryService.recoverInterruptedRecordings(in:)`（FR-15）も呼び、録音中にアプリが終了した行を復旧する。`task { }` で呼ぶと、先に始まった新しい録音を中断と誤認するおそれがあるため、録音を受け付ける前の `init()` で同期的に実行する。その前に、`PendingRecordingDeletions().recover(in:)`（FR-12）で前回中断された削除を再開し、`RecordingFinalizer.removeLeftovers()` で変換の途中で残った音声の写しを消す。

`task { }` はWhisperKit初期化より前に、以下の順で復旧・取り込み処理を実行する。

1. `RecordingViewModel.endOrphanedLiveActivities()`（FR-19）で、前回の録音中に終了して残ったLive Activityを片付ける。続けて `CloudTranscriptionService.shared.activeRecordingIds()`（FR-17）
   中で `reattachSession()` を呼んでbackgroundセッションを再接続し、`pendingTasks` をUserDefaultsから復元する。OSが送信を続けている録音のIDを返す
2. `RecordingRecoveryService.recoverStuckStatuses(context:uploadingRecordingIds:)`（FR-15）
   中断されたまま残っている `transcribing`/`summarizing` ステータスを復旧する。手順1で得た、送信が続いている録音は中断とみなさない（未処理に戻すと、再実行で二重に課金される）。続けて `CloudTranscriptionService.shared.cancelOrphanedUploads(context:)`（FR-12）で、録音が削除された送信を取り消す
3. `CloudTranscriptionService.cleanupOrphanedPendingUploads()`（コードレビュー🟡4対応）。続けて `SummaryFormatStore().removeDeletedRecordings(context:)` で、削除された録音の要約の形式の記憶を消す（FR-05）。`PartialTranscriptStore` も同じように消す（FR-17）
   `PendingUploads` 内で1時間以上残っている孤立した一時ファイルを削除する
4. `PendingImportService.importPendingFiles(context:)`（FR-21）
   共有シート経由でインポート待ちになっている音声ファイルを取り込む。続けて `RecordingFinalizer.finalizeAll(in:isRecording:)`（FR-15）で、中身がADTSのまま残った音声をm4aへ直す
5. `AutoSummarizeService.summarizePendingTranscriptions(context:)`（FR-18）
   クラウド方式（FR-17）完了後に連鎖実行されなかった要約を拾う。復旧（手順2）の直後に `AutoSummarizeService.didFinishLaunchRecovery` を `true` にし、それまでは要約を始めない
6. `transcriptionService.initialize()`（FR-00）
   WhisperKitモデルを使える状態にする。保存済みなら通信せず、オーバーレイも出さない（2-4節）

起動後は、`UIApplication.didBecomeActiveNotification` を受けるたびに手順5と同じ処理を呼ぶ（FR-18）。

**FR-17（クラウド文字起こし）対応：** background URLSessionがアプリ終了後に転送を完了した場合、iOSは `UIApplicationDelegate` の `application(_:handleEventsForBackgroundURLSession:completionHandler:)` を呼び出してアプリを起動する。SwiftUIの `App` プロトコルは直接このコールバックを受け取れないため、`@UIApplicationDelegateAdaptor` で薄いAppDelegateを追加し、受け取った `completionHandler` を `CloudTranscriptionService.shared.backgroundCompletionHandler` に保存する。

> **重要な修正（実際の課金インシデントで判明・2026-08-21）：** アプリが完全終了した状態でこの経路から再起動される場合、SwiftUIの `.task { }`（4-2節冒頭・ルートViewに付与）が実行される保証がない（Viewが実際に描画されない起動のため）。`CloudTranscriptionService.shared.reattachSession()`（`pendingTasks` をUserDefaultsから復元する処理。2-6節参照）が `.task { }` からしか呼ばれていなかったため、この起動経路では `pendingTasks` が空のまま `urlSession(_:task:didCompleteWithError:)` が発火し、`guard let recordingId = pendingTasks[taskId] else { return }` でレスポンス（文字起こし結果・トークン使用量）が丸ごと破棄されていた。Gemini側は音声を最後まで処理済み（課金対象）のため、実機で自己集計トークン使用量（概算¥43相当）とGoogle公式請求額（実測¥998）に約23倍の差が生じるインシデントが発生した。対応として、このAppDelegateの中でも `reattachSession()` を呼び、SwiftUIのView描画に依存せず確実に復元するよう修正した。順番は、`backgroundCompletionHandler` を保存してから `reattachSession()` を呼ぶ。再接続でイベントの配信が再開する前に、ハンドラを登録しておくため。

```swift
import SwiftUI

// FR-17：background URLSessionがアプリ終了後に転送を完了した場合、iOSはこのAppDelegateを介してアプリを起動する
final class AppDelegate: NSObject, UIApplicationDelegate {
    @MainActor
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        // FR-17：イベント配信の再開前にハンドラを登録する。再接続はSwiftUIの描画に依存しない。
        CloudTranscriptionService.shared.backgroundCompletionHandler = completionHandler
        CloudTranscriptionService.shared.reattachSession()
    }
}

@main
struct MPMMApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    let persistenceController = PersistenceController.shared
    @StateObject private var transcriptionService = TranscriptionService.shared
    @State private var initError: Error? = nil

    init() {
        MPMMTheme.applyGlobalAppearance()
        // FR-12：新しい録音を受け付ける前に、前回中断された削除を再開する。
        PendingRecordingDeletions().recover(in: persistenceController.viewContext)
        // FR-12：変換の途中で終了して残った、音声の写しを消す。
        RecordingFinalizer.removeLeftovers()
        // FR-15：同じく録音を受け付ける前に、録音中のまま終了した行を復旧する。
        RecordingRecoveryService.recoverInterruptedRecordings(in: persistenceController.viewContext)
        RecordingSyncService.shared.activateSession()  // Apple Watchからのファイル転送受信を有効化（FR-20）
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.managedObjectContext, persistenceController.viewContext)
                .environmentObject(transcriptionService)
                .preferredColorScheme(.dark)
                .tint(MPMMTheme.accent)
                .task {
                    // FR-19：前回の録音中にアプリが終了していた場合、残ったLive Activityを片付ける
                    await RecordingViewModel.endOrphanedLiveActivities()
                    // FR-17：backgroundセッションを再接続し、進行中の転送イベントを受け取れるようにする
                    let uploadingIds = await CloudTranscriptionService.shared.activeRecordingIds()
                    await RecordingRecoveryService.recoverStuckStatuses(
                        context: persistenceController.viewContext, uploadingRecordingIds: uploadingIds
                    )
                    AutoSummarizeService.didFinishLaunchRecovery = true
                    // FR-12：録音を消した直後に終了していた場合に備え、録音のない送信を取り消す
                    await CloudTranscriptionService.shared.cancelOrphanedUploads(context: persistenceController.viewContext)
                    // コードレビュー🟡4対応：転送完了イベントが届かず残り続けたPendingUploadsの孤立ファイルを掃除する
                    CloudTranscriptionService.cleanupOrphanedPendingUploads()
                    // FR-05：削除された録音の、要約の形式の記憶を消す。途中までの文字起こしの印（FR-17）も同じ
                    SummaryFormatStore().removeDeletedRecordings(context: persistenceController.viewContext)
                    PartialTranscriptStore().removeDeletedRecordings(context: persistenceController.viewContext)
                    // FR-21：共有シート（Share Extension）経由でインポート待ちの音声ファイルを取り込む
                    await PendingImportService.importPendingFiles(context: persistenceController.viewContext)
                    // FR-15・FR-21：異常終了で残った録音や、取り込んだADTSの音声を、長さが正しく出るm4aへ直す
                    await RecordingFinalizer.finalizeAll(in: RecordingFileLocation.recordingsDirectory) {
                        AudioRecorderService.shared.isRecording(to: $0)
                    }
                    // FR-18：クラウド文字起こし完了後、連鎖実行されなかった要約を拾って実行する
                    await AutoSummarizeService.summarizePendingTranscriptions(context: persistenceController.viewContext)
                    do {
                        try await transcriptionService.initialize()
                    } catch {
                        initError = error
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    // FR-18：ロック中や他のアプリの使用中に終わった文字起こしを、戻ったときに要約する
                    Task {
                        await AutoSummarizeService.summarizePendingTranscriptions(context: persistenceController.viewContext)
                    }
                }
                .onOpenURL { url in
                    // FR-11：ウィジェットのタップだけを受け取る。Info.plistにURLスキームを登録すると、
                    // 他のアプリやWebページからも録音を始められるため、登録しない。
                    if url.scheme == "mpmm", url.host == "startRecording" {
                        NotificationCenter.default.post(name: .mpmmStartRecording, object: nil)
                    }
                }
                .alert("モデルの読み込みに失敗しました", isPresented: .constant(initError != nil)) {
                    Button("OK") { initError = nil }
                } message: {
                    Text("ネットワーク接続を確認し、アプリを再起動してください。")
                }
                .overlay {
                    if transcriptionService.isInitializing {
                        ZStack {
                            Color.black.opacity(0.4).ignoresSafeArea()
                            VStack(spacing: 16) {
                                ProgressView()
                                    .tint(.white)
                                Text("音声認識モデルを準備中...\n(初回は数分かかる場合があります)")
                                    .foregroundStyle(.white)
                                    .font(.subheadline)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    }
                }
        }
    }
}
```

`RecordingListView.swift` 側の購読：
```swift
.onReceive(NotificationCenter.default.publisher(for: .mpmmStartRecording)) { _ in
    showRecordingView = true
}
```

`Core/Notifications.swift`：
```swift
import Foundation

extension Notification.Name {
    static let mpmmStartRecording = Notification.Name("mpmmStartRecording")
}
```

---

### 4-2-1. RecordingDetailView.swift（本実装版 重要差分）

```swift
// ① import 追加（FR-07 要約の Markdown レンダリング）
import MarkdownUI   // swift-markdown-ui パッケージ（SPM で追加する）

// ② 要約タブの表示（モックの Text(text) を Markdown(text) に置き換える）
// モック（削除）
// Text(text)
//     .font(.body)
//     .frame(maxWidth: .infinity, alignment: .leading)

// 本実装（差し替え）
Markdown(text)   // Markdown レンダリング（見出し・箇条書き・テーブルに対応）

// ③ 再生コントロール（FR-06）。読み込めないときの文は PlaybackBar の中に出す
PlaybackBar(player: viewModel.playback)

// ④ コピー・共有・編集は、画面の下に固定する（FR-09）
.safeAreaInset(edge: .bottom, spacing: 0) { actionBar }

// ⑤ 編集は別の画面で行う（FR-08）
.sheet(isPresented: $isEditingTranscription) {
    TranscriptEditorView(text: transcription?.text ?? "", player: viewModel.playback, onSave: saveTranscription)
}
```

#### ⑥ ViewModelを経由しない失敗のフォールバック表示（コードレビュー🔴3・🟡1対応）

FR-17（クラウド文字起こし）はbackground URLSessionのデリゲート内で完了し、FR-18（起動時遅延要約）はアプリ起動処理から直接サービスを呼ぶ。どちらも `RecordingDetailViewModel` を経由しないため、失敗しても `viewModel.transcriptionError` / `viewModel.summaryError` には何も入らない。Core Data上の `status` だけが `"error"` になる。

このままでは「まだ文字起こししていません」という誤った表示になってしまうため、両タブに `status == .error` を見るフォールバック分岐を置く。表示文言には `Recording.lastErrorDetail`（サービス側が保存した詳細。1-1節参照）を使い、未設定の場合のみ汎用文言にフォールバックする。

- **文字起こしタブ**：`status == .error` かつ文字起こしテキストが空のとき
  → 「文字起こしできませんでした」と、`recording.lastErrorDetail` をもとにした案内（`ErrorAdvice`。FR-07「エラーの案内」）
  → タップで方式選択シート（FR-16）を再表示する

- **要約タブ**：`status == .error` かつ文字起こしテキストが存在し、要約が空のとき
  （文字起こしは成功しているので要約側の失敗と判断できる）
  → 「要約できませんでした」と、同じ形の案内
  → タップで要約を再実行する

```swift
// 文字起こしタブ側（要約タブも同じ形）
} else if recording.statusEnum == .error, transcription?.text?.isEmpty != false {
    // FR-15 エラー①：音声を読めない録音（0秒）は、再試行しても成功しない
    errorPanel(title: "文字起こしできませんでした", detail: recording.lastErrorDetail ?? "もう一度試してください。",
               retry: recording.duration > 0 ? { viewModel.presentMethodSheet() } : nil)
}
```

#### ⑦ 途中までの文字起こしの案内（FR-17・FR-07）

`PartialTranscriptStore` の印がある録音では、文章の上に `partialNotice` を出す。要約の「作り直せませんでした」（`remakeNotice`）と同じ枠（`noticeCard`）を使う。

- 文章がある間は、やり直しに失敗してもエラーの画面に切り替えず、文章を見せ続ける。理由は `viewModel.transcriptionError`、なければ `status == .transcribed` のときの `lastErrorDetail` から出す
- やり直している間は、文字起こしの編集・コピーと、要約タブの「要約を作る」を出さない。編集はやり直しの結果で消え、要約は状態を取り合うため
- `remakeNotice` は `status == .summarized` のときだけ出す。`transcribed` の `lastErrorDetail` は、文字起こしのやり直しの失敗を表すため
- 文は `PartialTranscriptText.message(failure:hasSummary:)`（`Models/DisplayText.swift`）で組み立てる

---

### 4-3. RecordingListView.swift（本実装版 差分）

```swift
// モック（削除）
// @State private var recordings = MockData.recordings

// 本実装（追加）
@FetchRequest(
    sortDescriptors: [NSSortDescriptor(keyPath: \Recording.createdAt, ascending: false)],
    animation: .default
)
private var recordings: FetchedResults<Recording>

@Environment(\.managedObjectContext) private var viewContext
@EnvironmentObject private var transcriptionService: TranscriptionService

// RecordingView の onSave クロージャは不要になる（Core Data 経由で自動反映）
.fullScreenCover(isPresented: $showRecordingView) {
    RecordingView()
        .environment(\.managedObjectContext, viewContext)
        .environmentObject(transcriptionService)
}

// 日付の見出しと名前の検索（FR-03）
// 並びは作成日時の新しい順なので、同じ見出しは必ず続いている
let shown = recordings.filter { $0.matchesName(searchText) }
let title = RecordingDates.section(for: recording.createdAt ?? now, now: now)

// 録音ボタンは行に重ねず、下に場所を取る。検索中は出さない
.safeAreaInset(edge: .bottom, spacing: 0) { if !isSearching || recordings.isEmpty { recordButton } }

// 詳細への遷移は行の外に置く。名前の変更や日付の変わり目で行が動いても、開いている詳細を閉じない
.navigationDestination(for: Recording.self) { RecordingDetailView(recording: $0, onDelete: …) }

// 削除処理（FR-12）
private func delete(_ recording: Recording) {
    do {
        try recording.deleteWithAssociatedData(in: viewContext)
        Task { await CloudTranscriptionService.shared.cancelOrphanedUploads(context: viewContext) }
    } catch {
        showDeleteError = true
    }
    deleteTarget = nil
}
```

---

### 4-4. RecordingView.swift（本実装版 差分）

```swift
// モック（削除）
// let onSave: (MockRecording) -> Void

// 本実装（追加）
@StateObject private var viewModel = RecordingViewModel()
@Environment(\.managedObjectContext) private var viewContext

// FR-01 エラー①：マイク権限なし → 設定アプリを開くアラート
.alert("マイクの使用を許可してください",
       isPresented: Binding(get: { viewModel.error == .permissionDenied },
                            set: { if !$0 { viewModel.error = nil } })) {
    Button("設定を開く") {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
    Button("キャンセル", role: .cancel) {}
} message: {
    Text("設定 > MPMM > マイク から許可できます")
}

// FR-01：破棄は必ず確かめる。確認の間も録音は続ける
.confirmationDialog("この録音を破棄しますか？", isPresented: $showDiscard, titleVisibility: .visible) {
    Button("保存して終了") { stop() }
    Button("破棄する", role: .destructive) { … }
    Button("録音を続ける", role: .cancel) {}
}

// stopRecording 後の処理
private func stopRecording() async {
    let autoTranscribed = await viewModel.stopRecording(context: viewContext)
    if autoTranscribed, let id = viewModel.currentRecordingId() {
        // SCR-02 に遷移（NavigationLink で対応）
        navigateToDetail(recordingId: id)
    } else {
        dismiss()
    }
}
```

---

### 4-5. SettingsView.swift（本実装版 差分）

```swift
// 初期化（UserDefaults・Keychain から読み込み）。autoTranscribe・autoSummarize の初期値は true
.onAppear { loadSettings() }

private func loadSettings() {
    let ud = UserDefaults.standard
    if let v = ud.object(forKey: "autoTranscribe") as? Bool { autoTranscribe = v }
    if let v = ud.object(forKey: "autoSummarize") as? Bool { autoSummarize = v }
    apiKeyText = KeychainService.load(key: "GeminiAPIKey") ?? ""
}

// トグル変更時（即時保存）
.onChange(of: autoTranscribe) { _, newValue in
    UserDefaults.standard.set(newValue, forKey: "autoTranscribe")
    if !newValue {
        autoSummarize = false
        UserDefaults.standard.set(false, forKey: "autoSummarize")
    }
}
.onChange(of: autoSummarize) { _, newValue in
    UserDefaults.standard.set(newValue, forKey: "autoSummarize")
}

// APIキー保存（NF-02）。空のキーでは「保存」ボタンを押せない
private func saveAPIKey() {
    do {
        try KeychainService.save(key: "GeminiAPIKey", value: apiKeyText)
        saveError = false
        isSaved = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            isSaved = false
        }
    } catch {
        saveError = true
    }
}

// Gemini API利用料金の概算表示（FR-10）
@ObservedObject private var usageTracker = UsageTracker.shared

// 「集計をリセット」ボタン → 確認アラート → usageTracker.reset()
```

---

## 5. 型定義

### 5-1. Gemini API リクエスト / レスポンス型

`SummarizationService.swift` 内に定義する。

```swift
// MARK: - Gemini API Codable 型

struct GeminiRequest: Encodable {
    struct Content: Encodable {
        struct Part: Encodable {
            let text: String
        }
        let parts: [Part]
    }
    let contents: [Content]
}

struct GeminiResponse: Decodable {
    struct Candidate: Decodable {
        struct Content: Decodable {
            struct Part: Decodable {
                let text: String
            }
            let parts: [Part]
        }
        let content: Content
    }
    struct UsageMetadata: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let thoughtsTokenCount: Int?

        // FR-10：思考トークンは candidatesTokenCount に含まれず、出力の単価で請求される。
        var billedOutputTokens: Int { (candidatesTokenCount ?? 0) + (thoughtsTokenCount ?? 0) }
    }
    let candidates: [Candidate]
    let usageMetadata: UsageMetadata?
}
```

---

### 5-1-1. UsageTracker.swift（FR-10・Gemini API利用料金の概算集計）

`Services/UsageTracker.swift` に定義する。Gemini APIは実際の請求額を取得するAPIを提供しないため、レスポンスの `usageMetadata` から自前でトークン数を積算し、公開単価から概算額を算出する（Google側の実際の請求額とは一致しない場合がある）。

```swift
@MainActor
final class UsageTracker: ObservableObject {
    static let shared = UsageTracker()

    // gemini-3.5-flash-lite 標準料金（100万トークンあたりのドル。入力は文字・音声とも同じ、出力は思考トークンを含む。2026-12-23確認）
    private let inputPricePerMillionUSD = 0.30
    private let outputPricePerMillionUSD = 2.50
    // 概算換算レート（2026年7月時点のドル円相場を参考にした固定値）
    private let usdToJpyRate = 160.0

    @Published private(set) var totalInputTokens: Int
    @Published private(set) var totalOutputTokens: Int

    func record(inputTokens: Int, outputTokens: Int)  // geminiUsageInputTokens/OutputTokens に加算・保存
    func reset()                                       // 累積値を0に戻す

    var estimatedCostUSD: Double
    var estimatedCostJPY: Double
    var formattedCostJPY: String                       // 例: "約12円" / 1円未満は "1円未満"
}
```

`SummarizationService.callGemini()` は成功時、`decoded.usageMetadata` があれば `UsageTracker.shared.record(inputTokens:outputTokens:)` を呼び出す。

---

### 5-2. RecordingStatus.swift（本実装版・モックから継続使用）

```swift
import SwiftUI

enum RecordingStatus: String, CaseIterable {
    case recording    = "recording"
    case idle         = "idle"
    case transcribing = "transcribing"
    case transcribed  = "transcribed"
    case summarizing  = "summarizing"
    case summarized   = "summarized"
    case error        = "error"

    var label: String {
        switch self {
        case .recording:    return "録音中"
        case .idle:         return "未処理"
        case .transcribing: return "文字起こし中"
        case .transcribed:  return "文字起こし済み"
        case .summarizing:  return "要約中"
        case .summarized:   return "要約済み"
        case .error:        return "エラー"
        }
    }

    var color: Color {
        switch self {
        case .recording:    return .red
        case .idle:         return .gray
        case .transcribing: return .blue
        case .transcribed:  return .green
        case .summarizing:  return .blue
        case .summarized:   return .purple
        case .error:        return .orange
        }
    }
}
```

---

## 6. WidgetKit（MPMMWidget）

### 6-1. MPMMWidgetBundle.swift

```swift
import WidgetKit
import SwiftUI

@main
struct MPMMWidgetBundle: WidgetBundle {
    var body: some Widget {
        MPMMWidget()
    }
}
```

---

### 6-2. MPMMWidget.swift

```swift
import WidgetKit
import SwiftUI

// Timeline Entry（静的表示のためデータ不要）
struct MPMMEntry: TimelineEntry {
    let date: Date
}

// Provider（常に現在時刻のスナップショット1件のみ返す）
struct MPMMProvider: TimelineProvider {
    func placeholder(in context: Context) -> MPMMEntry {
        MPMMEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (MPMMEntry) -> Void) {
        completion(MPMMEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MPMMEntry>) -> Void) {
        completion(Timeline(entries: [MPMMEntry(date: Date())], policy: .never))
    }
}

// Widget 定義
struct MPMMWidget: Widget {
    let kind = "MPMMWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MPMMProvider()) { entry in
            MPMMWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("MPMM")
        .description("ワンタップで録音を開始します")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

// Widget View
struct MPMMWidgetEntryView: View {
    let entry: MPMMEntry
    @Environment(\.widgetFamily) var family

    var body: some View {
        switch family {
        case .systemSmall:
            // ホーム画面 Small
            Link(destination: URL(string: "mpmm://startRecording")!) {
                // 色はアプリの MPMMTheme と同じ値（ウィジェットのターゲットには Theme.swift を含めない）
                VStack(spacing: 12) {
                    // SCR-01 の録音ボタンと同じ見た目
                    ZStack {
                        Circle().stroke(recordRed.opacity(0.35), lineWidth: 3).frame(width: 80, height: 80)
                        Circle().fill(recordRed).frame(width: 68, height: 68)
                        Image(systemName: "mic.fill").font(.system(size: 26)).foregroundStyle(.white)
                    }
                    Text("録音を開始").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                }
            }
            .containerBackground(appBlack, for: .widget)

        case .accessoryCircular:
            // ロック画面 Circular
            // accessoryCircular は Link が動作しないため widgetURL を使用
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "mic.fill")
                    .font(.system(size: 20))
            }
            .widgetURL(URL(string: "mpmm://startRecording")!)

        case .accessoryRectangular:
            // ロック画面 Rectangular
            HStack(spacing: 8) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 18))
                VStack(alignment: .leading, spacing: 2) {
                    Text("MPMM")
                        .font(.headline)
                    Text("タップして録音")
                        .font(.caption2)
                }
            }
            .widgetURL(URL(string: "mpmm://startRecording")!)

        default:
            EmptyView()
        }
    }
}
```

> ⚠️ **Widget と Swift Concurrency 注意点**：Widget Extension は Main Target とは別プロセスで動作する。WhisperKit・Core Data・KeychainService は Widget Extension ターゲットには含めない。Widget は静的表示のみで、録音・文字起こし・要約はアプリ本体が処理する。

---

## 7. 実装順序（推奨）

Phase 5・6 での実装はこの順序で進めること：

| 順序 | 対象 | 対応FR |
|---|---|---|
| 1 | `PersistenceController` + Core Data モデル定義 | - |
| 2 | `KeychainService` | FR-10 |
| 3 | `RecordingStatus.swift`（enum は既存を流用） | FR-03 |
| 4 | `Recording+Extensions.swift` | FR-03 |
| 5 | `AudioRecorderService` | FR-01, FR-02, FR-13 |
| 6 | `RecordingViewModel` | FR-01, FR-02, FR-13 |
| 7 | `RecordingView`（本実装版） | FR-01, FR-02 |
| 8 | `RecordingListView`（本実装版） | FR-03, FR-12 |
| 9 | `TranscriptionService` | FR-00, FR-04 |
| 10 | `MPMMApp`（本実装版・WhisperKit初期化） | FR-00 |
| 11 | `AudioPlayerService` | FR-06 |
| 12 | `SummarizationService` | FR-05 |
| 13 | `RecordingDetailViewModel` | FR-04〜09 |
| 14 | `RecordingDetailView`（本実装版） | FR-04〜09 |
| 15 | `SettingsView`（本実装版） | FR-10 |
| 16 | `MPMMWidget` + `MPMMWidgetBundle` | FR-11 |
| 17 | `AudioRecorderService` のシングルトン化・`ObservableObject`化 | FR-19 |
| 18 | `RecordingActivityAttributes.swift`（メイン・Widget両ターゲットに追加） | FR-19 |
| 19 | `RecordingControlIntents.swift`（メイン・Widget両ターゲットに追加） | FR-19 |
| 20 | `RecordingLiveActivityWidget.swift`（`MPMMWidgetBundle` に追加） | FR-19 |
| 21 | `RecordingViewModel` へのLive Activity開始/更新/終了の統合 | FR-19 |
| 22 | ~~実機での技術検証（スパイク）〜27 Watch側実装~~ | FR-20（保留中。9章参照） |
| 28 | `MPMMShareExtension` ターゲットの追加（Xcode：File → New → Target → Share Extension） | FR-21 |
| 29 | App Group（`group.com.hoshikenta.MPMM`）の有効化（`MPMM`・`MPMMShareExtension`両ターゲット） | FR-21 |
| 30 | `ShareViewController.swift` / `ShareExtensionView.swift`（Share Extension側） | FR-21 |
| 31 | `PendingImportService.swift`（iPhone側・新規） | FR-21 |
| 32 | `MPMMApp.swift` への `PendingImportService.importPendingFiles(context:)` 統合 | FR-21 |

---

## 8. ライブアクティビティ（FR-19）

### 8-1. AudioRecorderService.swift（シングルトン化・変更差分）

`RecordingViewModel` が個別に生成していたインスタンスをシングルトンに変更し、App Intents（8-3節）からも同一インスタンスを参照できるようにする。一時停止状態を `@Published` で公開し、フォアグラウンド復帰時にSCR-03のUIへ即座に反映されるようにする。

```swift
import AVFoundation
import CoreData

@MainActor
class AudioRecorderService: NSObject, ObservableObject {
    static let shared = AudioRecorderService()

    @Published private(set) var isPaused: Bool = false
    @Published private(set) var isRecording: Bool = false

    private var recorder: AVAudioRecorder?
    private(set) var currentFileURL: URL?
    private(set) var currentRecordingId: UUID?

    // startRecording / stopRecording / currentAveragePower は既存のまま（2-2節参照）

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
}
```

`RecordingViewModel` は `private let recorderService = AudioRecorderService()` を `private let recorderService = AudioRecorderService.shared` に変更する。`isPaused` は `AudioRecorderService.shared.$isPaused` をCombineで購読するか、`.onAppear`/`scenePhase` の `.active` 復帰時に `recorderService.isPaused` から再同期する。

---

### 8-2. RecordingActivityAttributes.swift

メインアプリ（`MPMM`）・Widget Extension（`MPMMWidget`）の**両ターゲット**にファイルを追加する（Xcodeのターゲットメンバーシップで両方にチェック）。`LiveActivityIntent` のperformを正しくアプリ本体プロセスで実行させるため、Attributes/ContentStateの型定義を両プロセスが持つ必要がある。

```swift
import ActivityKit
import Foundation

struct RecordingActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        // 一時停止していない間はこの基準時刻からの経過をOS側が自動計算する
        // （実際の開始時刻 + それまでの合計一時停止時間）
        var effectiveStartDate: Date
        // 一時停止した瞬間の経過秒数（一時停止中の表示に使う固定値）
        var pausedElapsedSeconds: Double
        var isPaused: Bool
    }

    var recordingId: String
}
```

---

### 8-3. RecordingControlIntents.swift

同じく **両ターゲット**に追加する。`LiveActivityIntent` に準拠することで、Live Activity上のボタンをタップした際の `perform()` がメインアプリのプロセス内で実行される（Widget Extensionプロセスでは `AudioRecorderService.shared` の実体である録音セッションに到達できないため必須）。

> **実装上の注意（実機ビルドで確認済み）：** このファイルはWidget Extensionターゲットにも型解決のためコンパイルされるが、`perform()` 内で参照する `AudioRecorderService`・`PersistenceController`・`RecordingViewModel` はメインアプリターゲットにしか存在しない。そのため本体ロジックは `#if APP_TARGET ... #endif` で括る。`APP_TARGET` はMPMMターゲットの `SWIFT_ACTIVE_COMPILATION_CONDITIONS`（Debug・Release両方）にのみ追加し、Widget Extensionターゲットには追加しない。`LiveActivityIntent` の `perform()` は実行時にアプリ本体プロセスの（＝`APP_TARGET` が有効な）コンパイル済みコードが使われるため、この分岐で実害なく両立できる。

```swift
import AppIntents
import ActivityKit

struct ToggleRecordingPauseIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "一時停止/再開"

    @Parameter(title: "recordingId")
    var recordingId: String

    init() {}
    init(recordingId: String) { self.recordingId = recordingId }

    @MainActor
    func perform() async throws -> some IntentResult {
        let service = AudioRecorderService.shared
        if service.isPaused {
            service.resumeRecording()
        } else {
            service.pauseRecording()
        }

        if let activity = Activity<RecordingActivityAttributes>.activities.first(where: { $0.attributes.recordingId == recordingId }) {
            var state = activity.content.state
            if service.isPaused {
                // 一時停止：現在の経過秒数を固定値として保存する
                state.pausedElapsedSeconds = Date().timeIntervalSince(state.effectiveStartDate)
            } else {
                // 再開：基準時刻を「現在時刻 − 一時停止時点の経過秒数」に再計算し、ライブ更新を再開する
                state.effectiveStartDate = Date().addingTimeInterval(-state.pausedElapsedSeconds)
            }
            state.isPaused = service.isPaused
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
        return .result()
    }
}

struct StopRecordingIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "停止"

    @Parameter(title: "recordingId")
    var recordingId: String

    init() {}
    init(recordingId: String) { self.recordingId = recordingId }

    @MainActor
    func perform() async throws -> some IntentResult {
        // FR-19処理フロー（停止）参照：方式選択シートは表示せず、"idle"状態で保存するのみ
        let context = PersistenceController.shared.viewContext
        guard let id = UUID(uuidString: recordingId) else { return .result() }
        await RecordingViewModel.stopRecordingFromLiveActivity(recordingId: id, context: context)

        if let activity = Activity<RecordingActivityAttributes>.activities.first(where: { $0.attributes.recordingId == recordingId }) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        return .result()
    }
}
```

> **補足：** `StopRecordingIntent` から呼び出す `RecordingViewModel.stopRecordingFromLiveActivity(recordingId:context:)` は、既存の `stopRecording(context:presentMethodChoice:)` のインスタンスメソッドとは別に、`AudioRecorderService.shared` の状態から直接停止処理を行うstaticメソッドとして実装する（Live Activity起動時点でSCR-03の `RecordingViewModel` インスタンスが必ずしも生存しているとは限らないため）。処理内容はFR-19の「処理フロー（停止・Live Activityのボタンからの操作）」を参照。

---

### 8-4. RecordingLiveActivityWidget.swift

`MPMMWidgetBundle` に追加する（`MPMMWidget()` と並べて `body` に含める）。

```swift
import ActivityKit
import WidgetKit
import SwiftUI

struct RecordingLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            // ロック画面表示
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: context.state.isPaused ? "pause.circle.fill" : "record.circle.fill")
                        .foregroundStyle(context.state.isPaused ? .gray : .red)
                    if context.state.isPaused {
                        Text(formatted(context.state.pausedElapsedSeconds))
                            .font(.system(.title, design: .monospaced))
                    } else {
                        Text(timerInterval: context.state.effectiveStartDate...context.state.effectiveStartDate.addingTimeInterval(86400), countsDown: false)
                            .font(.system(.title, design: .monospaced))
                    }
                }
                Spacer()
                Button(intent: ToggleRecordingPauseIntent(recordingId: context.attributes.recordingId)) {
                    Image(systemName: context.state.isPaused ? "play.fill" : "pause.fill")
                }
                Button(intent: StopRecordingIntent(recordingId: context.attributes.recordingId)) {
                    Image(systemName: "stop.fill")
                }
            }
            .padding()
            .activityBackgroundTint(Color.black)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.isPaused ? "pause.circle.fill" : "record.circle.fill")
                        .foregroundStyle(context.state.isPaused ? .gray : .red)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.isPaused {
                        Text(formatted(context.state.pausedElapsedSeconds))
                    } else {
                        Text(timerInterval: context.state.effectiveStartDate...context.state.effectiveStartDate.addingTimeInterval(86400), countsDown: false)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Button(intent: ToggleRecordingPauseIntent(recordingId: context.attributes.recordingId)) {
                            Label(context.state.isPaused ? "再開" : "一時停止", systemImage: context.state.isPaused ? "play.fill" : "pause.fill")
                        }
                        Button(intent: StopRecordingIntent(recordingId: context.attributes.recordingId)) {
                            Label("停止", systemImage: "stop.fill")
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isPaused ? "pause.circle.fill" : "record.circle.fill")
                    .foregroundStyle(context.state.isPaused ? .gray : .red)
            } compactTrailing: {
                if context.state.isPaused {
                    Text(formatted(context.state.pausedElapsedSeconds))
                } else {
                    Text(timerInterval: context.state.effectiveStartDate...context.state.effectiveStartDate.addingTimeInterval(86400), countsDown: false)
                }
            } minimal: {
                Image(systemName: context.state.isPaused ? "pause.circle.fill" : "record.circle.fill")
                    .foregroundStyle(context.state.isPaused ? .gray : .red)
            }
        }
    }

    private func formatted(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}
```

`MPMMWidgetBundle.swift` は以下のように変更する。

```swift
@main
struct MPMMWidgetBundle: WidgetBundle {
    var body: some Widget {
        MPMMWidget()
        RecordingLiveActivityWidget()
    }
}
```

---

### 8-5. RecordingViewModel.swift（Live Activity統合・差分）

```swift
import ActivityKit

// 録音開始時（startRecording内、録音開始成功後に追加）
if #available(iOS 16.1, *) {
    let attributes = RecordingActivityAttributes(recordingId: recordingId.uuidString)
    let initialState = RecordingActivityAttributes.ContentState(
        effectiveStartDate: Date(),
        pausedElapsedSeconds: 0,
        isPaused: false
    )
    do {
        currentActivity = try Activity.request(attributes: attributes, content: .init(state: initialState, staleDate: nil))
    } catch {
        // FR-19 エラー①：Live Activity開始失敗は録音自体を止めない
        print("[LiveActivity Error]: \(error.localizedDescription)")
    }
}

// 一時停止/再開時（pauseRecording / resumeRecording内、アプリ内操作からの反映）
// 8-3節のToggleRecordingPauseIntent.perform()と同じロジックでcurrentActivityを更新する

// 停止・キャンセル時（stopRecording / cancelRecording内）
if #available(iOS 16.1, *) {
    await currentActivity?.end(nil, dismissalPolicy: .immediate)
    currentActivity = nil
}
```

`currentActivity: Activity<RecordingActivityAttributes>?` を `RecordingViewModel` のプロパティとして保持する。

### 8-6. Live Activity操作とアプリ内状態の同期（重要・実機テストで判明した修正）

初期実装では `RecordingViewModel.pauseRecording()`/`resumeRecording()` が `AudioRecorderService.shared` の呼び出しとタイマー制御・Live Activity更新を自分自身で直接行っていた。この場合、**Live Activity側のボタンから一時停止/再開・停止した際にアプリ内（SCR-03）の状態が一切追従しない**（タイマーが止まらない・`isRecording`が`true`のまま等）というバグが実機テストで発見された。原因は、`AudioRecorderService.shared`（App Intent経由で操作される）と`RecordingViewModel`のローカルな`@Published`状態が完全に分離しており、外部からの変更を検知する仕組みがなかったこと。

**対応：** `AudioRecorderService`に`isRecording`も`@Published`公開し（既存の`isPaused`に加えて）、`RecordingViewModel`が`init()`で両方をCombine購読する。`pauseRecording()`/`resumeRecording()`は`AudioRecorderService.shared`の呼び出しのみを行うシンプルな薄いラッパーとし、実際のタイマー制御・UI更新・Live Activity更新は購読側の`reconcilePausedState`/`reconcileRecordingStopped`に一本化する。これにより、操作がアプリ内ボタンから来てもLive Activityのボタンから来ても同じコードパスで一貫して反映される。

```swift
// AudioRecorderService.swift（追加分）
@Published private(set) var isPaused: Bool = false
@Published private(set) var isRecording: Bool = false
// startRecording内でrecorder?.record()成功後に isRecording = true
// stopRecording内で isRecording = false

// RecordingViewModel.swift
init() {
    recorderService.$isPaused
        .receive(on: DispatchQueue.main)
        .sink { [weak self] paused in self?.reconcilePausedState(paused) }
        .store(in: &cancellables)
    recorderService.$isRecording
        .receive(on: DispatchQueue.main)
        .sink { [weak self] recording in self?.reconcileRecordingStopped(recording) }
        .store(in: &cancellables)
}

func pauseRecording() { recorderService.pauseRecording() }
func resumeRecording() { recorderService.resumeRecording() }

private func reconcilePausedState(_ paused: Bool) {
    guard isRecording, isPaused != paused else { return }
    isPaused = paused
    // タイマー停止/再開・updateLiveActivity(isPaused:)をここで行う（詳細は実装コード参照）
}

private func reconcileRecordingStopped(_ recording: Bool) {
    // Live Activityの停止ボタンなど、stopRecording(context:)を経由しない停止を検知する
    guard isRecording, !recording else { return }
    isRecording = false
    stopTimers()
    currentActivity = nil
    currentRecording = nil
}
```

### 8-7. Live Activityから停止した際、SCR-03を自動的に閉じる（実機テストで判明した修正）

8-6の同期修正後、状態（`isRecording`/`isPaused`/タイマー）は正しく更新されるようになったが、**SCR-03（録音中画面）自体を閉じる処理がどこにも存在しない**ため、Live Activityの停止ボタンから停止した場合、SCR-03が「完了」状態の空白画面のまま開きっぱなしになり、ユーザーが自力で閉じる手段がなくなる不具合が実機テストで見つかった（`RecordingView.swift`の`dismiss()`呼び出しは、SCR-03自身の停止/キャンセルボタン・エラーアラート・方式選択シートのdismissハンドラからしか呼ばれておらず、外部トリガーの停止経路を想定していなかった）。

**対応：** `RecordingViewModel`に`shouldDismissAfterExternalStop: Bool`（`@Published`）を追加し、`reconcileRecordingStopped`が外部停止を検知した際に`true`にする。`RecordingView`はこれを`.onChange`で監視し、`dismiss()`を呼ぶ。

```swift
// RecordingViewModel.swift
@Published var shouldDismissAfterExternalStop: Bool = false

private func reconcileRecordingStopped(_ recording: Bool) {
    guard isRecording, !recording else { return }
    isRecording = false
    stopTimers()
    currentActivity = nil
    currentRecording = nil
    shouldDismissAfterExternalStop = true
}
```

```swift
// RecordingView.swift（.onDisappearの直後に追加）
.onChange(of: viewModel.shouldDismissAfterExternalStop) { _, shouldDismiss in
    if shouldDismiss { dismiss() }
}
```

この`shouldDismissAfterExternalStop`は`reconcileRecordingStopped`の中でのみ`true`になる（8-6節の通り、アプリ内の停止ボタン経由の場合は`stopRecording(context:)`が先に`isRecording = false`を設定済みのため`reconcileRecordingStopped`のguardで弾かれ、発火しない）。そのためアプリ内操作による既存のdismiss/シート表示ロジックとは競合しない。

`.receive(on: DispatchQueue.main)` を挟むことで、`AudioRecorderService`側の同期的なプロパティ変更と、この購読ハンドラの実行タイミングを次のRunLoopに逃がし、自己トリガー時（アプリ内ボタン操作）のタイミング競合を避けている。

### 8-8. アプリ内とLive Activityの経過時間表示のズレ修正（実機テストで判明した修正）

初期実装では、アプリ内（`RecordingViewModel.elapsedSeconds`）は1秒ごとにインクリメントする独立したカウンタ、Live Activity側は`effectiveStartDate`からの連続計算（`Text(timerInterval:)`）と、それぞれ別の計測方式を使っていた。この結果、実機テストで両者の表示に最大1秒程度のズレが生じることが判明した（例：アプリ内が「00:00:10」、Live Activityが「00:00:11」）。

**対応：** `RecordingViewModel`に`recordingEffectiveStartDate`・`pausedElapsedSeconds`を保持し、アプリ内の経過時間表示・Live Activityの表示の両方がこの同じ基準値を参照するように統一した。アプリ内の1秒タイマーは「加算」ではなく、毎回`Date().timeIntervalSince(recordingEffectiveStartDate)`から再計算する方式に変更した。

```swift
private var recordingEffectiveStartDate = Date()
private var pausedElapsedSeconds: Double = 0

// 録音開始時
recordingEffectiveStartDate = Date()
pausedElapsedSeconds = 0

// 経過時間タイマー（1秒ごとにDateから再計算。加算しない）
private func startElapsedTimer() {
    elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
        guard let self else { return }
        Task { @MainActor in
            self.elapsedSeconds = Int(Date().timeIntervalSince(self.recordingEffectiveStartDate))
        }
    }
}

// 一時停止時
pausedElapsedSeconds = Date().timeIntervalSince(recordingEffectiveStartDate)
elapsedSeconds = Int(pausedElapsedSeconds)

// 再開時
recordingEffectiveStartDate = Date().addingTimeInterval(-pausedElapsedSeconds)
startElapsedTimer()
```

`startLiveActivity`/`updateLiveActivity`は独自に`effectiveStartDate`/`pausedElapsedSeconds`を計算せず、`RecordingViewModel`が保持するこれらの値をそのまま`ContentState`に渡すように変更した。これにより、両者は常に同じ基準時刻から計算されるため、ズレは（丸め誤差程度を除き）発生しなくなる。

### 8-9. 着信などによる録音の中断（FR-02 エラー②）

`AudioRecorderService` は `AVAudioSession` の通知を受け、対象の録音IDを `interruptedRecordingId` で公開するだけにする。保存とアラートは `RecordingViewModel` が行う。

| 担当 | 処理 |
|---|---|
| `AudioRecorderService.endsRecording(_:)` | 通知が録音の終了にあたるかを判定する。対象は割り込みの `.began` と `mediaServicesWereReset`。`.ended` と、理由が `appWasSuspended` の通知は除く |
| `AudioRecorderService.interruptedRecordingId` | 録音中・一時停止中に中断されたとき、その録音IDを入れる。次の録音開始で `nil` に戻す |
| `AudioRecorderService.recordedTime` | 録れていた秒数の控え。音量の取得時と一時停止時に更新する。中断後の `currentTime` は使えないため、音声の長さを読み込めないときに `finalDuration` へ渡す |
| `RecordingViewModel.finishInterruptedRecording()` | `stopRecording(context:presentMethodChoice: false)` で保存し、`.interrupted` を `error` に入れる。全体を `beginBackgroundTask` で囲み、ライブアクティビティの終了まで待つ |

`finishInterruptedRecording()` は、`interruptedRecordingId` の購読と、`startRecording(context:)` の最後の2か所から呼ぶ。録音の開始直後は `currentRecording` が未設定で、購読側だけでは中断を取りこぼすため。先に動いた方が `isRecording` を `false` にするので、二重には保存しない。

`reconcileRecordingStopped` は、届いた値に加えて `recorderService.isRecording` も確認する。購読開始時の初期値（`false`）が録音開始後に遅れて届くと、外部からの停止と誤認して録音の情報を消すため。

### 8-10. 録音中のアプリの終了（FR-02・FR-15）

| 担当 | 処理 |
|---|---|
| `AudioRecorderService` | `UIApplication.willTerminateNotification` を受けたら、その場で `recorder.stop()` を呼んで音声ファイルを閉じる。通知の処理から戻るとプロセスが終わるため、`receive(on:)` や `Task` で後回しにしない。`status` は変更しない |
| `RecordingRecoveryService.recoverInterruptedRecordings(in:)` | 次回起動時の `init()` で、`"recording"` の行の音声を `AVAudioFile` で開く。長さが0秒より長ければ `duration` と `"idle"`、それ以外は `"error"` と `lastErrorDetail` を保存する |
| `RecordingFinalizer.finalize(_:)` | 中身がADTSの録音を、再圧縮せずにm4aへ直す。録音の停止時に呼ぶ |
| `RecordingFinalizer.finalizeAll(in:isRecording:)` | 起動時に、録音フォルダに残ったADTSの音声を直す。いま録音中のファイルは `AudioRecorderService.isRecording(to:)` で除く |

通知は、アプリの終わり方によっては来ない（異常終了・電池切れ）。m4aは閉じるまで1秒も読めないため、録音中はADTSで書く。ADTSは閉じられていなくても、書き出し済みの分を `AVAudioFile` で読める。

**形式の選択（2026-12-25の実験）**：macOS 15で、書き込み中のプロセスを強制終了して比べた。m4aは開けず、CAFに入れたAACは0秒になり、ADTSだけが読めた。`AVAudioRecorder` で録音中の10.6秒の時点で終了し、10.3秒分が読めた。

**変換の決まり**
- ADTSのままでは `AVAudioPlayer` と `AVURLAsset` が長さを誤るため、必ず直す
- 先頭の2バイトで見分け、ADTS以外には触れない
- `AVURLAsset` は拡張子と中身が違うと開けないため、一時フォルダに `.aac` の別名（ハードリンク）を作って渡す
- 変換後の長さが元と0.5秒以上違えば使わない。失敗したら元のファイルを残し、次回起動時にやり直す
- 入れ替えの直前に、元のファイルがあることをメインスレッドで確かめる。確かめないと、変換中に削除された音声（FR-12）が元に戻る
- 削除のやり直しを待っている音声（`.pending-deletions` に目印がある）は変換しない。入れ替えると別のファイルとみなされ、消えずに残る
- 変換の途中で終了すると、一時フォルダ（`tmp/RecordingFinalizer/`）に音声の写しが残る。次回起動時の `init()` で `removeLeftovers()` が消す

---

## 9. Apple Watch連携（FR-20・保留中）

> ⚠️ **保留中（2026-08-14）**：本章の設計・実装は完了しコンパイル・インストールも成功したが、実機（Apple Watch Series 3・watchOS 8.8.2）でのWatchConnectivityペアリング認識が最後まで解消せず、動作検証は完了していない。機種・OS世代の組み合わせによる既知の相性問題と判断し保留。設計・コードは将来の再開に備えて残す。代替はFR-21（10章）参照。

Watch単体（`AVAudioRecorder`）で録音し、停止後に`WCSession.transferFile`でiPhoneへ転送する。iPhone側はFR-19までに存在しない新規サービス（`RecordingSyncService`）で受信する。architecture.mdの「Apple Watchでの録音フロー」参照。

### 9-1. WatchAudioRecorderService.swift（Watch側・新規）

`MPMM Watch App`ターゲットにのみ追加する。iPhone側の`AudioRecorderService`とは別プロセス・別ファイルシステムのため独立したクラスとする。録音設定（AAC/44,100Hz/128kbps/モノラル）はFR-01と統一する。

```swift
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
    // ユーザーの実機Apple Watch（Series 3）はwatchOS 8.8.2までしか対応せず、
    // AVAudioApplication.requestRecordPermission()（watchOS 10+限定）が使えないため、
    // watchOS 4.0から存在するコンプリーションハンドラ形式のAPIをasync/awaitでラップして使う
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
```

---

### 9-2. RecordingSyncService.swift（iPhone側・新規）

Apple Watchからのファイル転送を受信し、Core DataにRecordingエンティティを作成する。`MPMM`（メイン）ターゲットにのみ追加する。

```swift
import WatchConnectivity
import CoreData

@MainActor
class RecordingSyncService: NSObject, WCSessionDelegate {
    static let shared = RecordingSyncService()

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
            print("[RecordingSyncService Error]: activation failed - \(error.localizedDescription)")
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    // MARK: - Watchからのファイル受信（FR-20処理フロー「iPhone側の受信」）
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // Apple公式仕様：このメソッドを抜けるとシステムが元ファイルを削除するため、同期的に移動する
        guard
            let metadata = file.metadata,
            let recordingIdString = metadata["recordingId"] as? String,
            let recordingId = UUID(uuidString: recordingIdString),
            let createdAtInterval = metadata["createdAt"] as? TimeInterval,
            let duration = metadata["duration"] as? Double,
            let title = metadata["title"] as? String
        else {
            print("[RecordingSyncService Error]: invalid metadata from Watch transfer")
            return
        }

        let recordingsDir = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        var destinationURL = recordingsDir.appendingPathComponent("\(recordingId.uuidString).m4a")

        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: file.fileURL, to: destinationURL)
        } catch {
            print("[RecordingSyncService Error]: failed to move file - \(error.localizedDescription)")
            return
        }

        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? destinationURL.setResourceValues(resourceValues)

        let createdAt = Date(timeIntervalSince1970: createdAtInterval)

        Task { @MainActor in
            let context = PersistenceController.shared.viewContext
            await context.perform {
                let r = Recording(context: context)
                r.id = recordingId
                r.title = title
                r.filePath = destinationURL.path
                r.duration = duration
                r.createdAt = createdAt
                r.status = RecordingStatus.idle.rawValue
                try? context.save()
            }
        }
    }
}
```

`MPMMApp.swift`の`init()`に以下を追加する。

```swift
init() {
    MPMMTheme.applyGlobalAppearance()
    RecordingSyncService.shared.activateSession()  // Apple Watchからのファイル転送受信を有効化（FR-20）
}
```

---

### 9-3. WatchRecordingViewModel.swift（Watch側・新規）

```swift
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
```

---

### 9-4. WatchRecordingView.swift（Watch側・新規）

```swift
import SwiftUI

struct WatchRecordingView: View {
    @StateObject private var viewModel = WatchRecordingViewModel()

    var body: some View {
        VStack(spacing: 12) {
            if viewModel.isRecording {
                Text(formattedElapsed)
                    .font(.system(.title2, design: .monospaced))

                HStack(spacing: 16) {
                    Button {
                        if viewModel.isPaused {
                            viewModel.resumeRecording()
                        } else {
                            viewModel.pauseRecording()
                        }
                    } label: {
                        Image(systemName: viewModel.isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        Task { await viewModel.stopRecording() }
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }

                if viewModel.isSyncing {
                    Text("iPhoneに送信中...")
                        .font(.caption2)
                }
            } else {
                Button {
                    Task { await viewModel.startRecording() }
                } label: {
                    Image(systemName: "mic.circle.fill")
                        .font(.system(size: 44))
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .alert("エラー", isPresented: Binding(
            get: { viewModel.error != nil },
            set: { if !$0 { viewModel.error = nil } }
        )) {
            Button("OK") { viewModel.error = nil }
        } message: {
            Text(viewModel.error ?? "")
        }
    }

    private var formattedElapsed: String {
        let h = viewModel.elapsedSeconds / 3600
        let m = (viewModel.elapsedSeconds % 3600) / 60
        let s = viewModel.elapsedSeconds % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }
}
```

---

### 9-5. MPMM_Watch_AppApp.swift（Watch側・新規エントリーポイント）

```swift
import SwiftUI

@main
struct MPMM_Watch_AppApp: App {
    init() {
        WatchAudioRecorderService.shared.activateSession()
    }

    var body: some Scene {
        WindowGroup {
            WatchRecordingView()
        }
    }
}
```

---

### 9-6. 実装前の技術検証（スパイク・必須）

FR-20の「実装前の技術検証」に対応する。本格実装（9-1〜9-5節）の前に、以下を実機（Apple Watch・iPhone実機ペア）で最小コードにより確認する。

| # | 検証内容 | 確認方法 | 未確認だった場合の対応 |
|---|---|---|---|
| 1 | watchOS単体アプリで`AVAudioRecorder`による録音が開始できるか | 9-1節の`startRecording()`相当の最小コードを実行し、ファイルが生成され`recorder.isRecording == true`になることを確認する | 実現できない場合、Watch連携機能自体を見送る |
| 2 | Watch画面消灯・手首を下げた状態でも録音が継続するか | `UIBackgroundModes: [audio]`設定込みで録音を開始し、画面を消灯・手首を下げた状態で60秒以上待機後、ファイルサイズが増加しているか（またはWatch上のUIに復帰した際に経過時間が正しく進んでいるか）を確認する | 継続しない場合、「Watch画面を点灯したまま録音する」という制約をFR-20・basic_design.md相当の注意書きとしてユーザーに提示する設計に見直す |
| 3 | `WCSession.transferFile`でWatch→iPhone間のファイル転送が実機で成功するか | Watchで録音・停止し、iPhone側`RecordingSyncService`の`session(_:didReceive:)`が呼ばれてCore DataにRecordingが作成されることを確認する（Simulatorは非対応のため必ず実機で行う） | 失敗する場合、ペアリング設定・Bundle ID・Capabilities（Xcodeの"WatchConnectivity"実質は自動有効）を再確認する |

検証で問題が見つかった場合は、実装を止めてユーザーに結果を報告し、設計を見直す。

---

## 10. 共有シート経由でのインポート（FR-21）

Voice Memos等の他アプリで録音された音声ファイルを、iOS標準の共有シート（`UIActivityViewController`が表示するシステムのシート）経由でMPMMに取り込む。Share Extension（`MPMMShareExtension`）が共有元アプリから音声ファイルを受け取り、App Group共有コンテナの`PendingImports/`へ一時保存する。メインアプリは起動時にこのフォルダをスキャンし、Core DataへRecordingエンティティとして取り込む。architecture.mdの「共有シート経由のインポートフロー」参照。

### 10-1. Info.plist（`MPMMShareExtension`ターゲット）

`NSExtensionActivationRule`に音声コンテンツタイプ（`public.audio`準拠のUTI）を1件のみ受け付ける述語を指定し、写真・テキスト等の共有時にMPMMが共有シートの候補に表示されないようにする。

```xml
<key>NSExtension</key>
<dict>
    <key>NSExtensionAttributes</key>
    <dict>
        <key>NSExtensionActivationRule</key>
        <string>SUBQUERY (
            extensionItems,
            $extensionItem,
            SUBQUERY (
                $extensionItem.attachments,
                $attachment,
                ANY $attachment.registeredTypeIdentifiers UTI-CONFORMS-TO "public.audio"
            ).@count == 1
        ).@count == 1</string>
    </dict>
    <key>NSExtensionMainStoryboard</key>
    <string></string>
    <key>NSExtensionPrincipalClass</key>
    <string>$(PRODUCT_MODULE_NAME).ShareViewController</string>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.share-services</string>
</dict>
```

> `NSExtensionMainStoryboard`は使用しない（`NSExtensionPrincipalClass`で直接`UIViewController`サブクラスを指定するSwiftUIベースの構成のため、Xcodeのテンプレートが生成する`MainInterface.storyboard`は削除する）。

### 10-2. ShareViewController.swift（Share Extension・新規）

`NSExtensionItem`から音声ファイルの`NSItemProvider`を取得し、一時ファイルURLをロードした上で`ShareExtensionView`（SwiftUI）をホストする。

```swift
import UIKit
import SwiftUI
import UniformTypeIdentifiers

class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        loadSharedAudio { [weak self] fileURL in
            guard let self else { return }
            let hostingController = UIHostingController(rootView: ShareExtensionView(
                fileURL: fileURL,
                onAdd: { self.handleAdd(fileURL: fileURL) },
                onCancel: { self.extensionContext?.completeRequest(returningItems: nil) }
            ))
            self.addChild(hostingController)
            hostingController.view.frame = self.view.bounds
            hostingController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            self.view.addSubview(hostingController.view)
            hostingController.didMove(toParent: self)
        }
    }

    // MARK: - 共有アイテムの読み込み
    private func loadSharedAudio(completion: @escaping (URL?) -> Void) {
        guard
            let item = extensionContext?.inputItems.first as? NSExtensionItem,
            let provider = item.attachments?.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.audio.identifier) })
        else {
            completion(nil)
            return
        }
        provider.loadFileRepresentation(forTypeIdentifier: UTType.audio.identifier) { url, error in
            // loadFileRepresentationが渡すURLはコールバック終了後に無効になるため、
            // 一時ディレクトリへ即座にコピーしてから使う
            guard let url, error == nil else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: tempURL)
            try? FileManager.default.copyItem(at: url, to: tempURL)
            DispatchQueue.main.async { completion(tempURL) }
        }
    }

    // MARK: - 「追加」タップ時（FR-21処理フロー・ステップ5）
    private func handleAdd(fileURL: URL?) {
        guard
            let fileURL,
            let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PendingImportService.appGroupIdentifier)
        else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }
        let pendingDir = containerURL.appendingPathComponent("PendingImports", isDirectory: true)
        try? FileManager.default.createDirectory(at: pendingDir, withIntermediateDirectories: true)
        let destinationURL = pendingDir.appendingPathComponent("\(UUID().uuidString).m4a")
        try? FileManager.default.copyItem(at: fileURL, to: destinationURL)
        extensionContext?.completeRequest(returningItems: nil)
    }
}
```

> `PendingImportService.appGroupIdentifier`（10-4節）はメイン・Share Extension両ターゲットに追加する（App Group識別子の文字列を一箇所で管理するため）。

### 10-3. ShareExtensionView.swift（Share Extension・新規）

```swift
import SwiftUI

struct ShareExtensionView: View {
    let fileURL: URL?
    let onAdd: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text("MPMMに追加")
                .font(.headline)

            if let fileURL {
                Text(fileURL.lastPathComponent)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                // FR-21 エラー②：音声ファイルとして読み込めなかった場合
                Text("このファイルは追加できません")
                    .foregroundStyle(.red)
            }

            HStack(spacing: 16) {
                Button("キャンセル", role: .cancel, action: onCancel)
                Spacer()
                if fileURL != nil {
                    Button("追加", action: onAdd)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding()
    }
}
```

### 10-4. PendingImportService.swift（iPhone側・新規）

`RecordingRecoveryService.swift`（FR-15）と同じ「起動時に一度だけスキャンして復旧する」パターンに従う。

```swift
import Foundation
import CoreData
import AVFoundation

enum PendingImportService {
    // Share Extension（10-2節）とApp Group識別子を共有する
    static let appGroupIdentifier = "group.com.hoshikenta.MPMM"

    // MARK: - 起動時の取り込み（FR-21処理フロー「メインアプリ側の取り込み」）
    static func importPendingFiles(context: NSManagedObjectContext) async {
        guard
            let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
        else { return }
        let pendingDir = containerURL.appendingPathComponent("PendingImports", isDirectory: true)
        guard
            let files = try? FileManager.default.contentsOfDirectory(at: pendingDir, includingPropertiesForKeys: nil),
            !files.isEmpty
        else { return }

        for fileURL in files {
            let asset = AVURLAsset(url: fileURL)
            let duration = (try? await asset.load(.duration))?.seconds ?? 0

            guard duration > 0 else {
                // FR-21 エラー①：音声データなし
                print("[PendingImportService Error]: invalid duration for \(fileURL.lastPathComponent)")
                try? FileManager.default.removeItem(at: fileURL)
                continue
            }

            let recordingId = UUID()
            let recordingsDir = FileManager.default
                .urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("recordings", isDirectory: true)
            try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
            let destinationURL = recordingsDir.appendingPathComponent("\(recordingId.uuidString).m4a")

            do {
                try FileManager.default.moveItem(at: fileURL, to: destinationURL)
            } catch {
                print("[PendingImportService Error]: failed to move file - \(error.localizedDescription)")
                continue
            }

            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            var mutableURL = destinationURL
            try? mutableURL.setResourceValues(resourceValues)
            let finalDuration = duration

            await context.perform {
                let r = Recording(context: context)
                r.id = recordingId
                r.title = Self.makeTitle()
                r.filePath = destinationURL.path
                r.duration = finalDuration
                r.createdAt = Date()
                r.status = RecordingStatus.idle.rawValue
                try? context.save()
            }
        }
    }

    private static func makeTitle() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return "インポート " + f.string(from: Date())
    }
}
```

`MPMMApp.swift`の`task { }`内、`RecordingRecoveryService.recoverStuckStatuses(context:)`の直後に以下を追加する。

```swift
await RecordingRecoveryService.recoverStuckStatuses(context: persistenceController.viewContext)
await PendingImportService.importPendingFiles(context: persistenceController.viewContext)  // FR-21
await AutoSummarizeService.summarizePendingTranscriptions(context: persistenceController.viewContext)
```

### 10-5. App Group有効化（Xcode設定）

`MPMM`・`MPMMShareExtension`の両ターゲットで、Signing & Capabilities → 「+ Capability」→ 「App Groups」を追加し、`group.com.hoshikenta.MPMM`にチェックを入れる（新規グループとして作成する）。
