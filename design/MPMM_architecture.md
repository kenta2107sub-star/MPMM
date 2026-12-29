# アーキテクチャ設計書

> **プロジェクト名**：MPMM（My Personal Meeting Minutes）
> **対象フェーズ**：Phase 1（MVP）のみ
> **このドキュメントの用途**：Claude Codeでの実装に使用する。技術スタック・システム構成・ディレクトリ構成・シークレット管理を記載している。
> **関連ドキュメント**：
> - `MPMM_requirements.md`（機能要件・非機能要件）
> - `MPMM_setup.md`（開発着手前チェックリスト・各種設定手順）
> - `MPMM_basic_design.md`（画面仕様・モック実装指示 ※技術スタック・ディレクトリ構成をSection 0に転記すること）

---

## 技術スタック

| カテゴリ | 採用技術 | 選定理由 |
|---|---|---|
| 言語 | Swift 5.9+ | iOS/WidgetKit必須。AVFoundation・WhisperKit・KeychainがすべてSwift-nativeで利用可能 |
| UIフレームワーク | SwiftUI | 宣言的UIで`@FetchRequest`によるCore Dataの自動UI反映が容易。iOS 16+でNavigationStackが安定 |
| アーキテクチャパターン | MVVM（View / ViewModel / Service） | Serviceにビジネスロジックを集約し、ViewはStateのみを持つ。Viewのテスト容易性を確保する |
| データ永続化 | Core Data | iOS標準ORM。`@FetchRequest`でSwiftUI Viewへのリアクティブなデータ連携が可能。サーバー不要 |
| 音声録音 | AVFoundation（AVAudioRecorder） | iOS標準。バックグラウンド録音・AAC出力・音量取得（averagePower）に必要な機能をすべて提供 |
| 音声再生 | AVFoundation（AVAudioPlayer） | iOS標準。シーク・一時停止・再生完了コールバックを提供 |
| 文字起こし | WhisperKit（`openai_whisper-large-v3_turbo` 固定） | MITライセンス・Swift Package。CoreML/Apple Neural Engine経由でオンデバイス実行。処理速度を優先しturboモデルに固定（ユーザー選択UIなし）。APIコスト0円 |
| Markdownレンダリング | swift-markdown-ui | SwiftUI向けMarkdownレンダリングの標準的OSSライブラリ。見出し・箇条書き・テーブルを正確にレンダリング |
| 要約 | Gemini API（`gemini-3.5-flash-lite`）via URLSession | A14がApple Intelligence非対応のためオンデバイスLLM不可。Geminiは無料枠あり・コンテキスト長が大きく長文文字起こしを一括処理可能。URLSessionで外部ライブラリ不要 |
| シークレット管理 | Keychain（Security.framework） | iOS標準。APIキーをアプリのSandbox外で暗号化保存。UserDefaultsへの平文保存を防ぐ |
| ウィジェット | WidgetKit | iOS 14+対応。ウィジェットのリンクで親アプリを起動して録音を開始する。URLスキームは外部から録音を始められないよう登録しない（FR-11） |
| ライブアクティビティ | ActivityKit | iOS 16.1+対応。録音中のロック画面・Dynamic Island表示（FR-19） |
| ライブアクティビティの操作 | App Intents（`LiveActivityIntent`） | iOS 17+対応。Live Activity上のボタン操作をアプリ本体プロセス内で実行するために必須（Widget Extensionプロセスでは録音中の`AVAudioRecorder`インスタンスに到達できないため） |
| Apple Watch連携 | WatchConnectivity | iPhone↔Apple Watch間のファイル転送（`transferFile`）に使用。iOS/watchOS標準フレームワークで外部ライブラリ不要（FR-20） |
| Watch単体アプリの音声録音 | AVFoundation（`AVAudioRecorder`、watchOS版） | watchOS 6+のUnified Process Runtimeにより、Watch単体アプリから直接利用可能（WebSearchで実装例を確認済み）。iPhone側（FR-01）と同じAAC/44.1kHz/128kbps/モノラル設定に統一する（FR-20） |
| パッケージ管理 | Swift Package Manager（SPM） | Xcode統合済み。CocoaPodsは不要 |
| 開発ツール | Xcode 16+ | SPM・SwiftUI Preview・Core Data Editorを使用 |
| 最小iOS バージョン | iOS 17.0 | ユーザー実機が iOS 26.5 のため。`AVAudioApplication.requestRecordPermission`・`onChange` 2引数構文等 iOS 17 API をそのまま使用する（`#available` 分岐不要） |
| 最小watchOS バージョン | watchOS 8.0 | ユーザーの実機Apple Watch（Series 3・モデル番号NQMF2ZP/A）がwatchOS 8.8.2までしか対応しない（Series 3のハードウェア上限。watchOS 9以降はSeries 4以降が必要）ため。マイク権限リクエストは`AVAudioApplication.requestRecordPermission()`（watchOS 10+限定）ではなく、watchOS 4.0から存在する`AVAudioSession.requestRecordPermission(_:)`（コンプリーションハンドラ形式）を`Watch App`ターゲットに限り使用する。iPhone側は引き続きiOS 17.0・`AVAudioApplication`のままとする（影響しない）。**Apple Watch連携（FR-20）は機種・OS世代の相性問題により保留中（2026-08-14）** |
| 共有シート受信 | Share Extension（`NSExtension`・音声コンテンツタイプに限定） | iOS標準の共有シート経由で他アプリ（Voice Memos等）が録音した音声ファイルを受け取るために使用。特定アプリに依存しない汎用的なUTIベースのフィルタリングで実現する（FR-21） |
| プロセス間データ共有 | App Groups | Share ExtensionとメインアプリのMPMMは別プロセス・別サンドボックスのため、一時ステージング領域（`PendingImports/`）の受け渡しにApp Groupの共有コンテナを使用する（FR-21）。Core Data本体・既存の録音ファイルはこの共有コンテナに移行しない（後述） |

### SPMパッケージ依存関係

| パッケージ | URL | バージョン | 用途 |
|---|---|---|---|
| WhisperKit | `https://github.com/argmaxinc/argmax-oss-swift` | 0.9.4（固定） | オンデバイス文字起こし |
| swift-markdown-ui | `https://github.com/gonzalezreal/swift-markdown-ui` | 2.3.0以上 | 要約のMarkdownレンダリング |

---

## Xcodeプロジェクト構成

### ターゲット

| ターゲット名 | 種別 | 説明 |
|---|---|---|
| `MPMM` | iOS App | メインアプリ |
| `MPMMWidget` | Widget Extension | ホーム画面ウィジェット（WGT-01） |
| `MPMM Watch App` | watchOS App | Apple Watch単体アプリ（WATCH-01・FR-20・保留中） |
| `MPMMShareExtension` | Share Extension | 共有シート経由の音声ファイル受信（SHARE-01・FR-21） |

### Info.plist 設定項目（メインターゲット）

| キー | 値 | 説明 |
|---|---|---|
| `NSMicrophoneUsageDescription` | `「会議の録音にマイクを使用します。」` | マイク権限ダイアログのメッセージ |
| `UIBackgroundModes` | `[audio]` | バックグラウンド録音を許可 |
| `NSSupportsLiveActivities` | `true` | ライブアクティビティ（FR-19）を有効化する |

`CFBundleURLTypes` は設定しない。登録すると、他のアプリやWebページから `mpmm://startRecording` を開いて録音を始められるため（FR-11）。

### Info.plist 設定項目（`MPMM Watch App`ターゲット）

| キー | 値 | 説明 |
|---|---|---|
| `NSMicrophoneUsageDescription` | `「マイクを使用して会議を録音します」` | マイク権限ダイアログのメッセージ（Watch上に表示） |
| `UIBackgroundModes` | `[audio]` | 画面消灯中・他watchOSアプリ表示中も録音を継続させるため。実機での継続動作は未検証（FR-20「実装前の技術検証」参照） |
| `WKRunsIndependentlyOfCompanionApp` | `true` | iPhoneが近くになくても単体で起動・録音できるようにする（Apple公式キー。ペアリングにはiPhone側アプリのインストールが前提） |
| `WKCompanionAppBundleIdentifier` | `com.hoshikenta.MPMM` | ペアとなるiOSアプリのBundle ID |

### Info.plist 設定項目（`MPMMShareExtension`ターゲット）

| キー | 値 | 説明 |
|---|---|---|
| `NSExtension` > `NSExtensionAttributes` > `NSExtensionActivationRule` | 音声コンテンツタイプ（`public.audio`準拠のUTI）を持つアイテムを1件のみ受け付ける述語 | 共有シートに「MPMM」が音声ファイル以外（写真・テキスト等）の共有時に表示されないようにする |
| `NSExtension` > `NSExtensionPointIdentifier` | `com.apple.share-services` | Share Extensionとして登録する |

### App Group設定

| App Group識別子 | 対象ターゲット | 用途 |
|---|---|---|
| `group.com.hoshikenta.MPMM` | `MPMM`・`MPMMShareExtension` | `PendingImports/`（Share Extensionが受け取った音声ファイルの一時ステージング領域）の共有のみに使用する。Core Data本体・`Documents/recordings/`（確定済みの録音ファイル）はこの共有コンテナに移行せず、メインアプリのサンドボックス内に留める（既存データへの影響を避けるため） |

---

## システム構成図

```
┌──────────────────────────────────────────────────────────┐
│                     iPhone（端末内完結）                    │
│                                                          │
│  [WGT-01 ウィジェット]                                    │
│       │ mpmm://startRecording                            │
│       ↓                                                  │
│  [MPMMApp.onOpenURL]                                     │
│       │                                                  │
│  [SCR-01 録音ボタン]                                     │
│       │                                                  │
│       ↓                                                  │
│  [AudioRecorderService]                                  │
│       │ AVAudioRecorder.record()                         │
│       │ AVAudioSession（.playAndRecord, audio BGMode）    │
│       ↓                                                  │
│  [.m4a → Documents/recordings/{UUID}.m4a]               │
│  [Core Data: Recording（status: recording → idle）]       │
│       │                                                  │
│       ├── autoTranscribe: true ──────────────────────┐  │
│       │                                              │  │
│       ↓                                              │  │
│  [手動:「文字起こしを始める」ボタン]       [自動トリガー]  │
│       │                                              │  │
│       └──────────────────────┬───────────────────────┘  │
│                              ↓                           │
│                   [TranscriptionService]                 │
│                        │ WhisperKit.transcribe(          │
│                        │   audioPath: filePath,          │
│                        │   language: "ja"               │
│                        │ )                               │
│                        ↓                                 │
│              [Core Data: Transcription保存]              │
│              [Core Data: Recording（status: transcribed）]│
│                        │                                 │
│                        ├── autoSummarize: true ───────┐  │
│                        │                              │  │
│                        ↓                              │  │
│              [手動:「要約を作る」ボタン]    [自動トリガー]  │
│                        │                              │  │
│                        └──────────────┬───────────────┘  │
│                                       ↓                  │
│                          [SummarizationService]          │
│                               │ KeychainService.load(    │
│                               │   "GeminiAPIKey"         │
│                               │ )                        │
│                               │                          │
└───────────────────────────────│──────────────────────────┘
                                │ URLSession POST
                                ↓
                   [Gemini API]
                   https://generativelanguage.googleapis.com
                   /v1beta/models/gemini-3.5-flash-lite:generateContent
                                │
                                ↓
┌───────────────────────────────│──────────────────────────┐
│                               ↓                          │
│                 [Core Data: Summary保存]                  │
│                 [Core Data: Recording（status: summarized）│
│                               │                          │
│                               ↓                          │
│                 [SCR-02 要約タブ（swift-markdown-ui）]     │
│                                                          │
│  ─────────────────────────────────────────────────────  │
│                                                          │
│  [SCR-06 再生]                                           │
│       │ AVAudioPlayer.play()                             │
│       ↓                                                  │
│  [AudioPlayerService]                                    │
│       │ AVAudioSession（.playback）                       │
│       ↓                                                  │
│  [.m4a → Documents/recordings/{UUID}.m4a]               │
│                                                          │
└──────────────────────────────────────────────────────────┘
```

### 処理の補足

| 処理 | クラス / メソッド | 認証・権限 |
|---|---|---|
| 録音開始 | `AudioRecorderService.startRecording()` | `AVAudioApplication.requestRecordPermission` |
| 録音停止 | `AudioRecorderService.stopRecording()` | - |
| 文字起こし | `TranscriptionService.transcribe(recordingId:)` | 不要（オンデバイス） |
| WhisperKit初期化 | `TranscriptionService.initialize()` | 不要（初回のみモデルDL。2回目以降は通信しない） |
| 要約 | `SummarizationService.summarize(recordingId:)` | Gemini APIキー（Keychain） |
| APIキー読み出し | `KeychainService.load(key:)` | - |
| ウィジェット起動 | `mpmm://startRecording` deep link | - |
| Markdownレンダリング | `MarkdownUI.Markdown(text)` | - |
| Watch側録音開始/停止 | `WatchAudioRecorderService.startRecording()` / `.stopRecording()` | `AVAudioApplication.requestRecordPermission()`（watchOS） |
| Watch→iPhoneファイル転送 | `WCSession.default.transferFile(_:metadata:)` | - |
| iPhone側受信・Core Data登録 | `RecordingSyncService.session(_:didReceive:)` | - |
| 共有シート受信 | `ShareViewController`（または`ShareExtensionView`） | 不要 |
| App Group共有領域への保存 | `PendingImportService.stageSharedFile(_:)` | App Group（`group.com.hoshikenta.MPMM`） |
| 起動時のインポート取り込み | `PendingImportService.importPendingFiles(context:)` | 不要 |

### Apple Watchでの録音フロー（FR-20）

```
┌──────────────────────────────┐          ┌──────────────────────────────────┐
│      Apple Watch（単体）        │          │            iPhone                │
│                              │          │                                  │
│  [WATCH-01 録音画面]           │          │                                  │
│       │ 「録音開始」タップ         │          │                                  │
│       ↓                      │          │                                  │
│  [WatchAudioRecorderService] │          │                                  │
│       │ AVAudioRecorder.record()│        │                                  │
│       ↓                      │          │                                  │
│  [.m4a → Watch内Documents/    │          │                                  │
│    recordings/{UUID}.m4a]    │          │                                  │
│       │ 「停止」タップ           │          │                                  │
│       ↓                      │          │                                  │
│  [WCSession.transferFile(    │          │                                  │
│    fileURL, metadata: [      │──────────▶│  [RecordingSyncService]          │
│    recordingId, createdAt,   │  ファイル転送 │    │ session(_:didReceive:)      │
│    duration, title])         │ （iPhone未接続│    │ file.fileURLを同期的に移動   │
│                              │  でもシステムが│    ↓                              │
│                              │  キューイング）│  [.m4a → Documents/recordings/  │
│                              │          │    {recordingId}.m4a]           │
│                              │          │  [Core Data: Recording作成       │
│                              │          │    status: "idle"]              │
│                              │          │       │                          │
│                              │          │       ↓                          │
│                              │          │  [SCR-01 一覧に反映（@FetchRequest）]│
└──────────────────────────────┘          └──────────────────────────────────┘
```

### 共有シート経由のインポートフロー（FR-21）

```
┌──────────────────────────────┐          ┌──────────────────────────────────┐
│  Voice Memos等（共有元アプリ）   │          │            iPhone（MPMM）          │
│                              │          │                                  │
│  [録音を選択 → 共有シート]      │          │                                  │
│       │                      │          │                                  │
│       ↓                      │          │                                  │
│  [SHARE-01: MPMMShareExtension]│         │                                  │
│       │ ファイル読み込み・表示     │          │                                  │
│       │ 「追加」タップ           │          │                                  │
│       ↓                      │          │                                  │
│  [App Group共有コンテナへコピー] │          │                                  │
│    group.com.hoshikenta.MPMM/│          │                                  │
│    PendingImports/{uuid}.m4a │          │                                  │
│                              │          │                                  │
└──────────────────────────────┘          │  （次回MPMM起動時）                 │
                                          │       ↓                          │
                                          │  [MPMMApp.task内でスキャン]        │
                                          │       │ AVURLAsset.duration取得    │
                                          │       ↓                          │
                                          │  [.m4a → Documents/recordings/  │
                                          │    {新規UUID}.m4a に移動]        │
                                          │  [Core Data: Recording作成       │
                                          │    status: "idle"]              │
                                          │  [PendingImports内の元ファイル削除]│
                                          │       │                          │
                                          │       ↓                          │
                                          │  [SCR-01 一覧に反映（@FetchRequest）]│
                                          └──────────────────────────────────┘
```

---

## ディレクトリ構成

```
MPMM.xcodeproj                         # Xcodeプロジェクトファイル本体（Assets・Info.plist・xcdatamodeldはこの階層）
MPMM/                                  # メインアプリターゲットのソース
│   ├── App/
│   │   ├── MPMMApp.swift              # @main: 中断復旧（RecordingRecoveryService）・WhisperKit初期化・onOpenURLハンドラ・グローバル外観設定
│   │   └── ContentView.swift          # ルートView（NavigationStackラッパー → SCR-01）
│   │
│   ├── Views/
│   │   ├── RecordingListView.swift    # SCR-01: 録音一覧（@FetchRequest使用・日付の見出し・名前の検索）
│   │   ├── RecordingDetailView.swift  # SCR-02: 録音詳細（再生コントロール・タブ・コピーと共有・名前の変更）
│   │   ├── TranscriptEditorView.swift # 文字起こしの編集（シート。FR-08）
│   │   ├── RecordingView.swift        # SCR-03: 録音中画面（波形・経過時間）
│   │   ├── TranscriptionMethodSheetView.swift # 文字起こし方式選択シート（オンデバイス/クラウド・推定時間と費用の表示。FR-16）
│   │   └── SettingsView.swift         # SCR-04: 設定（APIキー入力・自動実行トグル・利用料金概算表示）
│   │
│   ├── ViewModels/
│   │   ├── RecordingViewModel.swift   # SCR-03の状態管理（録音時間・波形レベル・録音開始停止）
│   │   └── RecordingDetailViewModel.swift  # SCR-02の状態管理（処理状態・エラー。再生位置は同じファイルのPlaybackViewModel）
│   │
│   ├── Activity/
│   │   ├── RecordingActivityAttributes.swift # ActivityKitのAttributes/ContentState定義（メイン・Widget両ターゲットに所属）
│   │   └── RecordingControlIntents.swift    # LiveActivityIntent準拠のApp Intents（一時停止/再開・停止。メイン・Widget両ターゲットに所属）
│   │
│   ├── Services/
│   │   ├── AudioRecorderService.swift # AVAudioRecorder管理（録音開始・停止・バックグラウンド設定）。シングルトン化（FR-19対応）
│   │   ├── AudioPlayerService.swift   # AVAudioPlayer管理（再生・シーク・一時停止・完了検知）
│   │   ├── TranscriptionService.swift # WhisperKitのラッパー（シングルトン・モデル初期化・文字起こし実行。オンデバイス方式・FR-04）
│   │   ├── CloudTranscriptionService.swift # background URLSessionでGemini APIに音声を送るクラウド文字起こし（FR-17）
│   │   ├── TranscriptionEstimator.swift # 方式選択シート用の処理時間・費用の推定計算（NF-08・FR-16）
│   │   ├── ProcessingProgressTracker.swift # 処理中の録音ごとの進み具合（FR-22）
│   │   ├── SummarizationService.swift # Gemini API通信（URLSession・チャンク分割。指示文はSummaryFormat）
│   │   ├── AutoSummarizeService.swift # 起動時と前面に戻ったときに、未要約の録音を要約する（FR-18）
│   │   ├── KeychainService.swift      # Keychain CRUD（save / load / delete）
│   │   ├── UsageTracker.swift         # Gemini API利用トークン数の自己集計・概算料金の算出（FR-10）
│   │   ├── RecordingFinalizer.swift   # 録音中の形式（ADTS）をm4aへ直す（録音の停止時と起動時。FR-02・FR-15）
│   │   ├── RecordingRecoveryService.swift # アプリ起動時に中断されたtranscribing/summarizing/recording状態を検知・復旧（FR-15）
│   │   ├── RecordingSyncService.swift # Apple Watchからのファイル転送受信・Core Data登録（`WCSessionDelegate`。FR-20・保留中）
│   │   └── PendingImportService.swift # App Group共有領域（PendingImports/）のスキャン・Core Data取り込み（FR-21）
│   │
│   ├── Core/
│   │   ├── PersistenceController.swift # NSPersistentContainerのシングルトン（viewContext提供）
│   │   └── Notifications.swift        # ウィジェット起動通知（`.mpmmStartRecording`）のNotification名定義
│   │
│   ├── Models/
│   │   ├── RecordingStatus.swift      # status文字列のenum定義とStatusBadge用Computed Property
│   │   ├── Recording+Extensions.swift # Recordingエンティティの拡張（statusEnum・formattedDuration等）
│   │   ├── SummaryFormat.swift        # 要約の3つの形式（名前・説明・Geminiへの指示文）と、録音ごとの記憶（FR-05）
│   │   ├── ProcessingProgress.swift   # 進み具合の%・残り時間・表示文の計算と、時間の目安（FR-22）
│   │   └── DisplayText.swift          # 画面に出す文章の組み立て（日付の見出し・表示名・段落・コピーの形・エラーの案内）
│   │
│   ├── Theme/
│   │   ├── Theme.swift                # デザインシステム（配色・タイポグラフィ・共通UIコンポーネント）
│   │   ├── Components.swift           # 共通のボタン・未処理やエラーの型・段階と進み具合の表示
│   │   └── MarkdownTheme.swift        # 要約タブのMarkdown表示テーマ
│   │
│   └── Tests/                         # MPMMTestsターゲットのユニットテスト
│       ├── RecordingStatusTests.swift
│       ├── ScreenLogicTests.swift     # 画面の文章と操作の判断
│       ├── SummaryFormatTests.swift   # 要約の3つの形式と作り直し
│       ├── MinutesOnlyTests.swift     # 議事録だけの作成（FR-23）
│       ├── ProcessingProgressTests.swift # 進み具合の計算と、処理とのつながり
│       ├── UsageTrackerTests.swift
│       └── RecordingRecoveryServiceTests.swift
│
├── MPMMWidget/                        # Widget Extensionターゲットのソース
│   ├── MPMMWidgetBundle.swift          # @main: Widget Bundle（アプリと同一Bundle IDのGroup）
│   ├── MPMMWidget.swift               # Smallウィジェット定義（StaticConfiguration・Link使用）
│   └── RecordingLiveActivityWidget.swift # ActivityConfiguration定義（ロック画面・Dynamic Island表示。FR-19）
│
└── MPMM Watch App/                    # watchOSアプリターゲットのソース（FR-20）
    ├── App/
    │   └── MPMM_Watch_AppApp.swift    # @main: WCSession.default.activate()を起動時に実行
    ├── Views/
    │   └── WatchRecordingView.swift   # WATCH-01: 録音画面（開始/一時停止/再開/停止ボタン・経過時間表示）
    ├── ViewModels/
    │   └── WatchRecordingViewModel.swift # 状態管理（経過時間・isPaused・WatchAudioRecorderServiceの呼び出し）
    └── Services/
        └── WatchAudioRecorderService.swift # watchOS版AVAudioRecorder管理・停止時のWCSession.transferFile呼び出し

MPMMShareExtension/                      # Share Extensionターゲットのソース（FR-21）
├── ShareViewController.swift           # NSExtensionのエントリーポイント。共有アイテムの受け取り
└── ShareExtensionView.swift            # SHARE-01: 確認画面（ファイル名表示・「追加」「キャンセル」ボタン）
```

> **補足：** Xcodeプロジェクト本体（`.xcodeproj`・`Assets.xcassets`・`Info.plist`・`MPMM.xcdatamodeld`・`Preview Content`）は `Xcode/` フォルダに配置し、上記のソースフォルダ（`MPMM/`・`MPMMWidget/`）を相対パス参照する構成になっている。

### 各ファイルの責務

| ファイル | 責務 |
|---|---|
| `App/MPMMApp.swift` | アプリエントリーポイント。`init()` でグローバル外観（`MPMMTheme.applyGlobalAppearance()`）と `RecordingSyncService.shared.activateSession()`（Apple Watchからのファイル転送を受け取るための`WCSession`有効化・FR-20・保留中）を呼び出し、`RecordingRecoveryService.recoverInterruptedRecordings(in:)` で録音中に終了した行を復旧する（FR-15）。`task { }` 内で①`RecordingViewModel.endOrphanedLiveActivities()`（残ったLive Activityの片付け・FR-19）と `CloudTranscriptionService.shared.activeRecordingIds()`（backgroundセッションを再接続し、送信が続いている録音を調べる・FR-17）→②`RecordingRecoveryService.recoverStuckStatuses(context:uploadingRecordingIds:)`（送信が続いているものを除く中断復旧・FR-15）と `cancelOrphanedUploads(context:)`（削除された録音の送信の取り消し・FR-12）→③`CloudTranscriptionService.cleanupOrphanedPendingUploads()`（孤立した一時ファイルの掃除）と `SummaryFormatStore().removeDeletedRecordings(context:)`（削除された録音の要約の形式の記憶・FR-05）、`PartialTranscriptStore().removeDeletedRecordings(context:)`（途中までの文字起こしの印・FR-17）→④`PendingImportService.importPendingFiles(context:)`（共有シート経由の取り込み・FR-21）と `RecordingFinalizer.finalizeAll`（残ったADTSをm4aへ直す・FR-15）→⑤`AutoSummarizeService.summarizePendingTranscriptions(context:)`（連鎖漏れ要約の実行・FR-18）→⑥WhisperKit初期化（`TranscriptionService.initialize()`）を順に非同期実行する。`onOpenURL` で `mpmm://startRecording` を受け取り `.mpmmStartRecording` 通知をpostする（Notifications.swift参照）。あわせて `@UIApplicationDelegateAdaptor` で `AppDelegate` を持ち、`application(_:handleEventsForBackgroundURLSession:)` でヘッドレス起動された場合も `reattachSession()` を確実に呼ぶ（`.task { }` の実行が保証されないため。FR-17） |
| `App/ContentView.swift` | `NavigationStack` をラップして `RecordingListView` をルートに設定する。WhisperKitモデル準備中はオーバーレイProgressViewを表示する |
| `Views/RecordingListView.swift` | `@FetchRequest(sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: false)])` で全Recordingを取得し、日付の見出しに分けて表示する。名前で絞り込む（FR-03）。セルタップで `RecordingDetailView` へ遷移する。スワイプ削除でFR-12を呼び出し、成功したら `cancelOrphanedUploads(context:)` で送信を取り消す。`.mpmmStartRecording` 通知を `onReceive` で購読し、ウィジェット起動時に録音画面を開く（FR-11） |
| `Views/RecordingDetailView.swift` | SCR-02。再生コントロール（FR-06）・「文字起こし」「要約」タブ（FR-07）・コピー/共有ボタン（FR-09）・名前の変更（FR-14）を持つ。タブ内でFR-07の状態に応じて、段階の表示/文章/未処理/エラーの案内を切り替える。再生位置が動くたびに文章まで作り直さないよう、再生コントロールは `PlaybackBar` に分け、`PlaybackViewModel` だけを監視させる |
| `Views/TranscriptEditorView.swift` | 文字起こしの編集画面（FR-08）。変更があるまま閉じようとしたら確認し、保存に失敗したら直した内容を残す。聞き直しながら直せるよう、再生の操作を持つ |
| `Views/RecordingView.swift` | SCR-03。`RecordingViewModel` の状態を表示する（録音中かどうか・経過時間・音量の波形・一時停止/停止ボタン）。破棄の前に確認する |
| `Views/TranscriptionMethodSheetView.swift` | 文字起こしの実行方式（オンデバイス／クラウド）を選ぶモーダル（FR-16）。`TranscriptionEstimator` が算出した推定処理時間と概算費用を各カードに表示する。カードの文言は `TranscriptionMethodCard` が組み立てる。録音停止直後は、名前の欄も出す（FR-14）。自動要約がオンの場合は、オンデバイスでも文字起こしの文章がGeminiへ送られ、要約の料金がかかることを示す。クラウド側のカードには、App Switcherでアプリを強制終了すると転送がキャンセルされる旨の注意書きを出す |
| `Views/SettingsView.swift` | SCR-04。`UserDefaults` からトグル状態を読み取り、変更を即時保存する。Gemini APIキーを `KeychainService` 経由で保存する。`UsageTracker` の概算利用料金を表示する |
| `ViewModels/RecordingViewModel.swift` | SCR-03の状態（`@Published` な経過時間・音量レベル・録音状態）を管理する。録音停止直後の名前の保存と、最近付けた名前の取り出しも担う（FR-14）。`AudioRecorderService` を呼び出して録音を制御する。録音停止後は画面遷移とは独立した `Task { }`（fire-and-forget）でFR-04・FR-05をバックグラウンド実行する（FR-02参照） |
| `ViewModels/RecordingDetailViewModel.swift` | SCR-02の状態（処理中フラグ・エラー）を管理する。再生位置と再生中フラグは、同じファイルの `PlaybackViewModel` に分ける。`TranscriptionService`・`SummarizationService`・`AudioPlayerService` を呼び出す |
| `Services/AudioRecorderService.swift` | `AVAudioRecorder` のライフサイクルを管理する。`AVAudioSession` のカテゴリ設定・録音開始・停止・音量レベル取得（`averagePower`）を担う。シングルトン（`.shared`）・`ObservableObject`（`@Published var isPaused`）とし、`RecordingViewModel` とApp Intents（`RecordingControlIntents.swift`）の両方から同一インスタンスを参照できるようにする（FR-19） |
| `Activity/RecordingActivityAttributes.swift` | `ActivityAttributes` 準拠の `RecordingActivityAttributes` と、その `ContentState`（`effectiveStartDate`・`pausedElapsedSeconds`・`isPaused`）を定義する。メインアプリ・Widget Extensionの両ターゲットに追加する必要がある（両プロセスから型を参照するため） |
| `Activity/RecordingControlIntents.swift` | `LiveActivityIntent` に準拠した `ToggleRecordingPauseIntent`・`StopRecordingIntent` を定義する。`perform()` はメインアプリのプロセス内で実行され、`AudioRecorderService.shared` を直接操作する。こちらもメイン・Widget両ターゲットへの追加が必須（`LiveActivityIntent`の実行はintentがアプリ本体のバンドルにも含まれていることが前提のため）。ただし`perform()`内で参照する`AudioRecorderService`・`PersistenceController`・`RecordingViewModel`はメインアプリターゲットにしか存在しないため、`#if APP_TARGET`で区切る（MPMMターゲットの`SWIFT_ACTIVE_COMPILATION_CONDITIONS`に`APP_TARGET`を追加し、Widget Extensionターゲットには追加しない。実機ビルドで検証済み：これがないとWidget Extension側のコンパイルが失敗する） |
| `MPMMWidget/RecordingLiveActivityWidget.swift` | `ActivityConfiguration<RecordingActivityAttributes>` を定義する。ロック画面表示（経過時間・状態アイコン・ボタン）とDynamic Island（`DynamicIsland` の `.compactLeading`/`.compactTrailing`/`.minimal`）の両方を実装する |
| `Services/AudioPlayerService.swift` | `AVAudioPlayer` のライフサイクルを管理する。再生・一時停止・停止・シーク・再生完了コールバック（`AVAudioPlayerDelegate`）を担う |
| `Services/TranscriptionService.swift` | WhisperKitのシングルトンインスタンスを保持する。`initialize()` で `openai_whisper-large-v3_turbo` 固定でモデルを初期化し（準備に成功した保存先を `UserDefaults` に覚え、次回からは通信せずに使う。`isInitializing` はダウンロードの呼び出し中だけ `true`。FR-00）、`transcribe(recordingId:)` で文字起こしを実行する。`UIApplication.shared.beginBackgroundTask` でバックグラウンド実行猶予を確保する。Core Dataへの保存と `Recording.status` の更新も担う。`@MainActor` で `PersistenceController.shared.viewContext` を使用する |
| `Services/CloudTranscriptionService.swift` | シングルトン（`.shared`）。`URLSessionConfiguration.background` で構成したセッションを使い、音声をbase64で埋め込んだリクエストをGemini APIへアップロードする（FR-17）。74MBを超える音声は、送信用に軽くしたコピー（AAC・モノラル・16kHz・32kbps）を作って送る。アプリ終了後の転送完了にも対応するため、taskIdentifier→recordingIdの対応表を`UserDefaults`に永続化し、`reattachSession()`で復元する。アップロード用の一時ファイルは `Application Support/PendingUploads/` に置き（tmpはバックグラウンド中に消去されるため）、iCloudバックアップから除外する。`cleanupOrphanedPendingUploads()` で起動時に孤立ファイルを掃除する。`cancelOrphanedUploads(context:)` で、録音が削除された送信を取り消す（FR-12） |
| `Services/TranscriptionEstimator.swift` | 録音時間から、オンデバイス方式の推定処理時間（NF-08で自己計測した実測レートを使用）とクラウド方式の概算費用（円）を算出する。`TranscriptionMethodSheetView`（FR-16）と、オンデバイスの残り時間（FR-22）に使う |
| `Services/ProcessingProgressTracker.swift` | シングルトン・`@MainActor`。文字起こしと要約の処理から値を受け取り、録音ごとの進み具合を持つ。`RecordingDetailView` と `RecordingListView` が1秒ごとに読む。クラウド方式の分は、アプリの終了後も続くため `UserDefaults` に保存する（FR-22） |
| `Services/SummarizationService.swift` | シングルトン・`@MainActor`。Gemini APIへの通信を担う。録音ごとの形式（`SummaryFormat`）の指示文を使った送信・チャンク分割（30,000文字超。途中で録音が削除されたら残りを送らない）・`URLSession` でのPOST送信・レスポンスのJSONデコードを行う。`beginBackgroundTask`（`expirationHandler` 付き）で画面ロック中の実行猶予を確保する。HTTP 429 は `quotaExhausted` として区別する。`usageMetadata` を `UsageTracker` に記録する。Core Dataへの保存と `Recording.status`・`lastErrorDetail` の更新も担う |
| `Services/AutoSummarizeService.swift` | アプリ起動時・前面に戻ったとき・前面でクラウド文字起こし（FR-17）が終わったとき・詳細画面からのオンデバイス文字起こし（FR-04）が終わったときに実行。まだ要約されていない録音（`status == "transcribed"` かつ要約なし）を拾い、`SummarizationService` を呼び出す（FR-18）。レート制限を考慮し並列実行せず1件ずつ順に処理し、アプリが前面から外れたら残りは次に戻ったときに回す。設定の「文字起こしの後に自動で要約する」がOFFの場合は何もしない。`RecordingRecoveryService`（状態を戻すだけ）とは目的が異なるため別ファイルに分離している |
| `Services/KeychainService.swift` | `kSecClassGenericPassword` を使ったKeychain CRUD（`save` / `load` / `delete`）を提供する静的クラス。アプリ全体で唯一のシークレット保存先 |
| `Services/UsageTracker.swift` | Gemini APIレスポンスの `usageMetadata` から入力/出力トークン数を `UserDefaults` に累積し、公開単価（gemini-3.5-flash-lite基準）から概算利用料金（円換算）を算出するシングルトン（FR-10） |
| `Services/RecordingFinalizer.swift` | 録音中のファイルは、途中で終わっても読めるADTSで書く。録音の停止時と起動時に、再圧縮せずにm4aへ直す（ADTSのままでは再生の長さが正しく出ないため）。変換に失敗したら元のファイルを残し、次回起動時にやり直す（FR-02・FR-15） |
| `Services/RecordingRecoveryService.swift` | アプリ起動時に一度だけ実行。バックグラウンド実行猶予切れ等で `status` が `transcribing`/`summarizing` のまま取り残された録音を検知し、実データの有無に応じて `idle`/`transcribed`/`summarized` に復旧する。`recording` のまま残った録音は、音声を読めれば `idle`、読めなければ `error` にする（FR-15） |
| `Services/RecordingSyncService.swift` | シングルトン（`.shared`）。`WCSessionDelegate` に準拠し、`activateSession()` で `WCSession.default.activate()` を呼び出す。`session(_:didReceive file:)` でApple Watchから転送されたファイルを `recordings/{recordingId}.m4a` へ同期的に移動し、`file.metadata` からCore DataのRecordingエンティティを作成する（`status: "idle"`。FR-20・保留中） |
| `Services/PendingImportService.swift` | `importPendingFiles(context:)` がApp Groupコンテナ内の `PendingImports/` フォルダをスキャンし、各音声ファイルの再生時間を取得した上で `Documents/recordings/` へ移動、Core DataにRecordingエンティティを作成する（`status: "idle"`）。処理後は元ファイルを削除する（FR-21） |
| `MPMMShareExtension/ShareViewController.swift` | Share Extensionの `NSExtension` エントリーポイント。`NSExtensionItem`/`NSItemProvider` から音声ファイルを読み込み、`ShareExtensionView`（SwiftUI）をホストする |
| `MPMMShareExtension/ShareExtensionView.swift` | SHARE-01。ファイル名を表示し、「追加」タップでApp Groupコンテナの `PendingImports/` へファイルをコピーして拡張機能を終了する。「キャンセル」タップで何もせず終了する |
| `MPMM Watch App/App/MPMM_Watch_AppApp.swift` | Watchアプリのエントリーポイント。`init()` で `WCSession.default.activate()` を呼び出す（iPhone側への転送を可能にするため） |
| `MPMM Watch App/Views/WatchRecordingView.swift` | WATCH-01。`WatchRecordingViewModel` の状態（経過時間・isPaused）を表示し、開始/一時停止/再開/停止ボタンを提供する |
| `MPMM Watch App/ViewModels/WatchRecordingViewModel.swift` | Watch側の録音状態（`@Published` な経過時間・isPaused）を管理する。`WatchAudioRecorderService` を呼び出して録音を制御する |
| `MPMM Watch App/Services/WatchAudioRecorderService.swift` | Watch上で `AVAudioRecorder` のライフサイクルを管理する（`AVAudioApplication.requestRecordPermission()`・録音開始/一時停止/再開/停止）。停止時に `recordingId`・`createdAt`・`duration`・`title` をmetadataとして `WCSession.default.transferFile(_:metadata:)` を呼び出す |
| `Core/PersistenceController.swift` | `NSPersistentContainer` のシングルトン（`PersistenceController.shared`）を提供する。`viewContext` を全Serviceが共有する。プレビュー用の `inMemory: true` インスタンスも提供する |
| `Core/Notifications.swift` | `Notification.Name` の拡張。`.mpmmStartRecording`（ウィジェットdeep link経由の録音開始通知）を定義する |
| `Models/RecordingStatus.swift` | `status` 文字列のenum（`recording / idle / transcribing / transcribed / summarizing / summarized / error`）。表示ラベルとバッジ色（`MPMMTheme` の各色）を提供する |
| `Models/ProcessingProgress.swift` | 進み具合の計算（オンデバイス・クラウド・要約の3つ）、画面に出す文（`ProgressReading`）、返事を待つ時間の目安（`ProgressEstimates`）（FR-22） |
| `Models/Recording+Extensions.swift` | Recordingエンティティに `statusEnum`（`RecordingStatus` enum変換）・`formattedDuration`（`"12分34秒"` 形式文字列）・`formattedCreatedAt` を追加する。途中までの文字起こしの印（`PartialTranscriptStore`・FR-17）もここに置く |
| `Models/SummaryFormat.swift` | 要約の3つの形式（標準・要点だけ・詳しい記録）の名前・説明・指示文と、録音ごとに選んだ形式の記憶（`SummaryFormatStore`）。Core Dataの形を変えないため `UserDefaults` に置く |
| `Models/DisplayText.swift` | 画面に出す文章を組み立てる。一覧の日付の見出し（`RecordingDates`）・表示名と検索（`Recording.displayTitle`）・段落（`TranscriptParagraphs`）・コピー用の形（`SummaryText`）・エラーの案内（`ErrorAdvice`）。保存されている文章は変えない |
| `Theme/Theme.swift` | 黒基調+アンバーのデザインシステム。配色（`MPMMTheme`）・タイポグラフィ（serif見出し／mono数値）・NavigationBar/List外観の一括設定を提供する |
| `Theme/Components.swift` | 共通のボタン（`MPMMFilledButtonStyle`。アンバーの上の文字は黒）・未処理とエラーの型（`StatePanel`）・段階の表示（`ProcessSteps`）・進み具合（`ProgressMeter`） |
| `Theme/MarkdownTheme.swift` | 要約タブの `swift-markdown-ui` 表示テーマ（`Theme.mpmm`）。`Theme.swift` の配色・タイポグラフィに準拠させる |
| `MPMM.xcdatamodeld` | 3エンティティ（Recording・Transcription・Summary）のスキーマ定義。詳細は下記「Core Dataスキーマ」参照。`Xcode/` フォルダ直下に配置 |
| `MPMMWidget/MPMMWidget.swift` | `StaticConfiguration` で3サイズ（`.systemSmall`・`.accessoryCircular`・`.accessoryRectangular`）のウィジェットを定義する。`Link(destination: URL(string: "mpmm://startRecording")!)` でアプリを起動する。更新はTimelineで固定（静的表示のため更新不要） |

---

## Core Dataスキーマ

### Recordingエンティティ

| 属性名 | 型 | オプショナル | 説明 |
|---|---|---|---|
| `id` | UUID | No | 主キー。`NSManagedObject` 生成時に `UUID()` をデフォルト値として設定 |
| `title` | String | No | 「yyyy/MM/dd HH:mm」形式の自動生成タイトル |
| `filePath` | String | No | Documents/recordings/{UUID}.m4a の絶対パス |
| `duration` | Double | No | 録音時間（秒）。録音停止後に更新する |
| `createdAt` | Date | No | 録音開始日時 |
| `status` | String | No | RecordingStatus enumのrawValue文字列 |
| `lastErrorDetail` | String | **Yes** | 直近の失敗の詳細メッセージ。バックグラウンド経由の失敗（FR-17・FR-18）はViewModelを経由しないため、詳細をここに残してSCR-02のエラーの案内で表示する。成功時は `nil` にクリアする |

### Transcriptionエンティティ

| 属性名 | 型 | オプショナル | 説明 |
|---|---|---|---|
| `id` | UUID | No | 主キー |
| `recordingId` | UUID | No | 対応するRecordingの `id` |
| `text` | String | No | 文字起こし結果テキスト（再実行時は上書き更新する） |
| `createdAt` | Date | No | 文字起こし実行日時 |
| `isEdited` | Boolean | No | ユーザーが手動編集した場合 `true`。文字起こし再実行時は `false` にリセットする |

### Summaryエンティティ

| 属性名 | 型 | オプショナル | 説明 |
|---|---|---|---|
| `id` | UUID | No | 主キー |
| `recordingId` | UUID | No | 対応するRecordingの `id` |
| `text` | String | No | 要約テキスト（Markdown形式。再実行時は上書き更新する） |
| `createdAt` | Date | No | 要約実行日時 |

> **Note**: Core DataのリレーションシップではなくUUIDで紐づける（WidgetターゲットへのCore Data共有を将来拡張する際に柔軟性を確保するため）
> **Note（FR-20）**: Apple Watch発の録音も同じRecordingエンティティとして保存される。`id`・`createdAt`・`title`・`duration`はWatch側で生成され、`WCSession`のmetadata経由でiPhone側に渡される（iPhone側での再生成や受信時刻での上書きは行わない）

---

## シークレット・設定管理

iOSアプリのため `.env` ファイルは使用しない。シークレットは以下の方法で管理する。

### Keychain（実行時シークレット）

| キー名 | 型 | 保存タイミング | 用途 |
|---|---|---|---|
| `GeminiAPIKey` | String | ユーザーがSCR-04（設定画面）で入力・保存したとき | Gemini API認証。`SummarizationService` が `KeychainService.load(key: "GeminiAPIKey")` で取得する |

### Info.plist（ビルド時設定）

| キー | 値 | 設定タイミング |
|---|---|---|
| `NSMicrophoneUsageDescription` | 「会議の録音にマイクを使用します。」 | Xcodeプロジェクト作成時 |
| `UIBackgroundModes` | `audio` | Xcode Signing & Capabilities で設定 |
| `NSSupportsLiveActivities` | `true` | Xcode Info タブで設定（FR-19） |

### UserDefaults（非シークレット設定）

ユーザーが設定画面（SCR-04）で変更するもの：

| キー | 型 | デフォルト値 | 用途 |
|---|---|---|---|
| `autoTranscribe` | Bool | `true` | 録音停止後に、文字起こしの方法を選ぶ画面を出すか |
| `autoSummarize` | Bool | `true` | 文字起こし後の自動要約有効/無効 |

アプリが内部状態として保存するもの（UIからは変更しない）：

| キー | 型 | 用途 |
|---|---|---|
| `geminiUsageInputTokens` | Int | Gemini APIの累積入力トークン数（`UsageTracker`・FR-10） |
| `geminiUsageOutputTokens` | Int | Gemini APIの累積出力トークン数（`UsageTracker`・FR-10） |
| `hasUsedCloudTranscription` | Bool | クラウド方式を一度でも使ったか。初回のみ方式選択シートに説明を出すために使う（FR-16） |
| `onDeviceTranscriptionSamples` | Data | オンデバイス文字起こしの実測サンプル。推定処理時間の算出に使う（`TranscriptionEstimator`・NF-08） |
| `lastSummaryFormat` | String | 前回選んだ要約の形式（FR-05） |
| `summaryFormats` | [String: String] | recordingId→選んだ要約の形式。もうない録音の分は起動時に消す（FR-05） |
| `partialTranscripts` | [String] | Geminiの返事が途中で切れ、途中までの文字起こしを保存した録音のrecordingId。もうない録音の分は起動時に消す（FR-17） |
| `minutesOnlyRecordings` | [String] | 最後に「議事録だけ」で処理した録音のrecordingId。送信の結果を要約として保存するかを決める。もうない録音の分は起動時に消す（FR-23） |
| `lastMinutesOnly` | Bool | 録音停止直後の方式選択シートで、前回「議事録だけ」を選んだか（FR-23） |
| `cloudTranscriptionPendingTasks` | [String: String] | background URLSessionのtaskIdentifier→recordingId対応表。プロセス終了をまたいで結果を紐づけるために永続化する（FR-17） |
| `cloudProgressRuns` | Data | クラウド方式で処理中の録音の進み具合。終わった分と、起動時に送信が残っていない分は消す（FR-22） |
| `cloudWaitRatios` / `minutesWaitRatios` / `summaryCallRatios` | [Double] | 返事を待った実際の時間と、仮の式の時間との比（直近5回）。残り時間の目安に使う（FR-22） |

> ⚠️ 文字起こしモデルは `openai_whisper-large-v3_turbo` にコード上で固定しており、UserDefaultsのキーも設定UIも持たない（「作らないこと」参照）。

> ⚠️ `GeminiAPIKey` は絶対に `UserDefaults` に保存しない。`KeychainService` のみ使用すること。

---

## 外部API仕様（Gemini API）

| 項目 | 値 |
|---|---|
| エンドポイント | `https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent` |
| 認証方式 | HTTPヘッダー `x-goog-api-key` |
| HTTPメソッド | POST |
| Content-Type | `application/json` |
| リクエストボディ | `{"contents": [{"parts": [{"text": "プロンプト"}]}]}` |
| レスポンス取得先 | `candidates[0].content.parts[0].text` |
| モデル | `gemini-3.5-flash-lite`（無料枠あり・高コンテキスト。日本語の精度は実地で未確認。`gemini-2.5-flash` の提供終了に伴い2026-12-23に変更） |
| チャンク分割閾値 | 30,000文字（超えた場合は30,000文字ずつ分割して個別要約→統合） |

---

## 非対応事項（Phase 1）

- **App GroupsによるCore Data・録音ファイル本体の共有**：WidgetターゲットからCore Dataを読む場合に必要だが、Phase 1のウィジェットは静的表示のみのため不要。Apple Watch連携（FR-20・保留中）も`WatchConnectivity`のファイル転送のみで完結させ使用しない。共有シート経由のインポート（FR-21）ではApp Groupsを使用するが、一時ステージング領域（`PendingImports/`）に限定し、Core Data本体・`Documents/recordings/`は共有コンテナに移行しない
- **iCloud Container**：クラウド同期は作らないため不要
- **Push Notifications**：不要
- **Background Tasks（BGTaskScheduler）**：文字起こし・要約は`Task { }`で実行。長時間のバックグラウンド処理はPhase 1では非対応（NF-06参照）
- **Watch側での文字起こし・要約・録音一覧表示**：requirements.md「作らないこと」参照。Watchは録音の開始/一時停止/再開/停止とiPhoneへの転送のみを担う
