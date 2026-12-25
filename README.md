# MPMM

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Platform](https://img.shields.io/badge/Platform-iOS%2017%2B-lightgrey)](https://developer.apple.com/ios/)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange)](https://swift.org)

> 会議を録音して、文字起こしと議事録の作成までを iPhone だけで終わらせるアプリ。

**MPMM**（My Personal Meeting Minutes）は、録音から議事録づくりまでをひとつながりにした、個人用の iOS アプリです。

---

## 目次

- [概要](#概要)
- [機能](#機能)
- [スクリーンショット](#スクリーンショット)
- [技術スタック](#技術スタック)
- [セットアップ](#セットアップ)
- [使い方](#使い方)
- [ディレクトリ構成](#ディレクトリ構成)
- [設定値とシークレット](#設定値とシークレット)
- [よくある問題](#よくある問題)
- [制約と未対応の機能](#制約と未対応の機能)
- [ドキュメント](#ドキュメント)
- [ライセンス](#ライセンス)

---

## 概要

会議の録音を後から聞き返して議事録に起こす、あの作業をなくしたくて作りました。

録音を止めると文字起こしが始まり、終わるとそのまま要約まで走ります。要約は内容の種類を判定して形式を変えます。複数人の議論なら「決定事項」と「アクションアイテム」を含む議事録に、手順の説明なら番号付きの作業まとめになります。

文字起こしの方式は2つあります。端末内で文字起こしする**オンデバイス方式**（WhisperKit / 文字起こしは0円）と、処理が速い**クラウド方式**（Gemini API）です。どちらを使うかは録音ごとにその場で選べて、選択画面には推定処理時間と概算費用が出ます。音声が端末の外に出るのは、クラウド方式を選んだときだけです。ただし要約は、どちらの方式でも文字起こしの文章を Gemini API に送るため、料金がかかります。送りたくないときは、設定で自動要約をオフにしてください。

日本語専用、自分ひとりで使う前提で作っています。アカウント登録もサーバーもありません。データはすべて端末内に置きます。

---

## 機能

**録音**

- **バックグラウンド録音**：画面をロックしても、他のアプリを開いても録音が続きます
- **一時停止・再開**：中断を挟んでも1つの録音として保存されます
- **ライブアクティビティ**：ロック画面と Dynamic Island に経過時間と操作ボタンを表示します
- **ホーム画面ウィジェット**：タップするとアプリが開いてすぐ録音が始まります

**文字起こし**

- **方式の選択**：オンデバイスとクラウドを録音ごとに選べます。推定処理時間と概算費用を見てから決められます
- **オンデバイス方式**：WhisperKit（`large-v3_turbo`）で端末内処理。文字起こしの費用は0円で、音声は外に出ません。自動要約がオンのときは、文字起こしの文章だけが Gemini API に送られます
- **クラウド方式**：Gemini API に音声を送って処理します。アプリを閉じても転送は続きます
- **テキストの編集**：認識結果を手で直せます

**要約**

- **内容に応じた6分類**：議事録・作業説明・講演・インタビュー・ブレスト・一般メモを自動判定して形式を変えます
- **長文の分割処理**：30,000文字を超える文字起こしは分割して要約し、最後に統合します
- **Markdown 表示**：見出し・箇条書き・テーブルをそのまま整形して表示します

**その他**

- **共有シートからの取り込み**：ボイスメモなど他のアプリで録音した音声を MPMM に取り込めます
- **コピー・共有**：文字起こしと要約をテキストとして書き出せます
- **利用料金の概算表示**：Gemini API の累積トークン数から概算額を円で表示します
- **中断処理の復旧**：処理中にアプリが落ちても、次の起動時に状態を戻して続きから実行します。録音中に落ちたり電池が切れたりしても、そこまでの音声は残ります

---

## スクリーンショット

<!-- TODO: 実機のスクリーンショットをここに追加する
     推奨：録音一覧（SCR-01）／録音詳細の要約タブ（SCR-02）／録音中（SCR-03）／ライブアクティビティ
     例： ![録音一覧](docs/images/screenshot-list.png) -->

_（準備中）_

---

## 技術スタック

| カテゴリ | 技術 |
|---|---|
| 言語 | Swift 5.9+ |
| UI | SwiftUI |
| アーキテクチャ | MVVM（View / ViewModel / Service） |
| データ永続化 | Core Data |
| 録音・再生 | AVFoundation |
| 文字起こし（オンデバイス） | WhisperKit（`openai_whisper-large-v3_turbo`） |
| 文字起こし（クラウド）・要約 | Gemini API（`gemini-3.5-flash-lite`） |
| Markdown レンダリング | swift-markdown-ui |
| シークレット管理 | Keychain（Security.framework） |
| ウィジェット | WidgetKit |
| ライブアクティビティ | ActivityKit + App Intents |
| 共有シート受信 | Share Extension + App Groups |
| パッケージ管理 | Swift Package Manager |
| 最小 iOS バージョン | iOS 17.0 |

---

## セットアップ

### 前提条件

- macOS + **Xcode 16 以上**
- **iOS 17 以上**の iPhone 実機（シミュレータではマイク録音を確認できません）
- Apple ID（無償の開発者アカウントで実機インストールまで可能）
- Google アカウント（Gemini API キーの取得に使用）

### 1. リポジトリの取得

```bash
git clone https://github.com/<your-account>/MPMM.git
cd MPMM
```

### 2. Xcode プロジェクトを開く

```bash
open Xcode/MPMM.xcodeproj
```

依存パッケージ（WhisperKit / swift-markdown-ui）は Swift Package Manager で管理しているため、Xcode が起動時に自動で解決します。

### 3. 署名の設定

`MPMM`・`MPMMWidget`・`MPMMShareExtension` の各ターゲットで、**Signing & Capabilities** タブの Team に自分の Apple ID を設定します。Bundle Identifier は自分のものに変更してください。

### 4. Gemini API キーを取得する

1. [Google AI Studio](https://aistudio.google.com/apikey) にアクセスする
2. 「APIキーを作成」をクリックする
3. 表示されたキー（`AIza...` で始まる文字列）を控える

> ⚠️ このキーをコード・Xcode の設定・Git 管理下のファイルに書かないでください。次の手順でアプリの設定画面から入力すると、Keychain に暗号化して保存されます。

### 5. 実機で起動して API キーを入力する

iPhone を USB で接続し、Xcode から `⌘R` で実行します。起動したら設定画面を開き、「Gemini APIキー」欄に手順4のキーを貼り付けます。

### 6. 動作を確認する

1. 30秒ほど何か話しながら録音する
2. 停止すると方式選択シートが出るので、オンデバイスを選ぶ
3. 一覧のステータスが「文字起こし中」→「要約済み」と進めば成功

> **⚠️ 初回起動時の注意**：WhisperKit のモデル（約1GB）を初回だけダウンロードします。Wi-Fi 環境で数分かかります。
>
> **⚠️ 実機テストを実行する場合**：`⌘U` でのテスト実行は、iPhone が Wi-Fi 接続だと失敗します。USB ケーブルで接続してください。

セットアップ手順の全項目（チェックリスト形式）は [`MPMM_setup.md`](./design/MPMM_setup.md) にあります。App Group・Share Extension・`APP_TARGET` フラグをゼロから設定し直す場合はそちらを参照してください。

---

## 使い方

### 録音する

一覧画面の下にある赤い丸ボタンをタップすると始まります。画面をロックしても、他のアプリに切り替えても録音は続きます。

録音中はロック画面と Dynamic Island に経過時間が出ます。一時停止・再開・停止はそこからも操作できます。

### 文字起こしの方式を選ぶ

録音を止めると、方式を選ぶシートが出ます。

```
文字起こし方式を選択

  オンデバイス
    推定時間：約3分
    費用：文字起こし0円＋要約の料金
    ⚠️ 自動要約がオンのため、文字起こしの文章がGoogleのサーバーに送信されます
    [ オンデバイスで実行 ]

  クラウド（Gemini API）
    推定時間：1〜2分程度（回線速度により変動）
    費用：約2円（概算）＋要約の料金
    ⚠️ 録音の音声データがGoogleのサーバーに送信されます
    ⚠️ 実行中にアプリをApp Switcherで完全終了すると失敗する場合があります
    [ クラウドで実行（Gemini） ]
```

これは自動要約がオンのときの表示です。オフにすると、オンデバイスは「無料」「費用：0円」と出ます。

オンデバイスの推定時間は直近の実測から出しています。初回は実測がないので「初回のため未計測」と出ます。

クラウドを初めて選んだときだけ、音声を送信することへの確認画面をはさみます。

### 要約を読む

文字起こしが終わると要約が自動で走ります。録音詳細画面の「要約」タブで読めます。

内容に応じて形式が変わります。会議の録音なら次のような議事録になります。

```markdown
# 議事録

## 概要
新機能のリリース時期について議論し、3月末を目標とすることで合意した。

## 議題・討議内容
- リリース時期：開発工数の見積もりから3月末が妥当と判断

## 決定事項
- リリース目標を3月末とする

## アクションアイテム
| 担当 | 内容 | 期限 |
|---|---|---|
| 田中 | 詳細スケジュールの作成 | 2/10 |
```

### 他のアプリの録音を取り込む

ボイスメモなど他のアプリで録音した音声も取り込めます。Apple Watch のボイスメモで録った音声を iPhone に持ってくる場合もこの流れです。

1. ボイスメモアプリで対象の録音を開く
2. 共有ボタンをタップして「MPMM」を選ぶ
3. 確認画面で「追加」をタップする
4. MPMM を開くと一覧に追加されている（ステータスは「未処理」）

取り込んだ録音は自動で文字起こしされません。詳細画面から手動で開始してください。

---

## ディレクトリ構成

```
MPMM/                                  # メインアプリターゲットのソース
│   ├── App/
│   │   ├── MPMMApp.swift              # @main: 起動時の復旧処理・WhisperKit初期化・AppDelegate
│   │   └── ContentView.swift          # ルートView
│   │
│   ├── Views/
│   │   ├── RecordingListView.swift    # SCR-01: 録音一覧
│   │   ├── RecordingDetailView.swift  # SCR-02: 録音詳細（再生・文字起こし・要約）
│   │   ├── RecordingView.swift        # SCR-03: 録音中画面
│   │   ├── TranscriptionMethodSheetView.swift # 文字起こし方式の選択シート
│   │   └── SettingsView.swift         # SCR-04: 設定
│   │
│   ├── ViewModels/
│   ├── Activity/                      # ライブアクティビティの型定義とApp Intents
│   │
│   ├── Services/
│   │   ├── AudioRecorderService.swift      # 録音（AVAudioRecorder）
│   │   ├── AudioPlayerService.swift        # 再生（AVAudioPlayer）
│   │   ├── TranscriptionService.swift      # オンデバイス文字起こし（WhisperKit）
│   │   ├── CloudTranscriptionService.swift # クラウド文字起こし（background URLSession）
│   │   ├── TranscriptionEstimator.swift    # 処理時間・費用の推定
│   │   ├── SummarizationService.swift      # 要約（Gemini API）
│   │   ├── AutoSummarizeService.swift      # 起動時の要約リカバリ
│   │   ├── RecordingFinalizer.swift        # 録音中の形式をm4aへ直す
│   │   ├── RecordingRecoveryService.swift  # 中断された状態の復旧
│   │   ├── PendingImportService.swift      # 共有シート経由の取り込み
│   │   ├── KeychainService.swift           # Keychain CRUD
│   │   └── UsageTracker.swift              # API利用料金の概算集計
│   │
│   ├── Core/                          # Core Data・Notification定義
│   ├── Models/                        # エンティティ拡張・ステータスenum
│   ├── Theme/                         # デザインシステム
│   └── Tests/                         # ユニットテスト
│
├── MPMMWidget/                        # Widget Extension（ウィジェット・ライブアクティビティ）
├── MPMMShareExtension/                # Share Extension（共有シート受信）
└── Xcode/                             # .xcodeproj・Assets・Info.plist・xcdatamodeld
```

---

## 設定値とシークレット

iOS アプリのため `.env` ファイルは使いません。

### Keychain

| キー名 | 必須 | 説明 | 取得場所 |
|---|---|---|---|
| `GeminiAPIKey` | ✅ | Gemini API の認証キー。要約とクラウド文字起こしに使用 | [Google AI Studio](https://aistudio.google.com/apikey) |

アプリの設定画面から入力すると Keychain に保存されます。`UserDefaults` には保存しません。

### UserDefaults（設定画面から変更できる項目）

| キー | 型 | デフォルト | 説明 |
|---|---|---|---|
| `autoTranscribe` | Bool | `true` | 録音停止後に文字起こしを自動で始めるか |
| `autoSummarize` | Bool | `true` | 文字起こし後に要約を自動で始めるか |

---

## よくある問題

**初回起動時に「音声認識モデルを準備中...」から進まない**

原因：WhisperKit のモデル（約1GB）をダウンロードしています。
対処：Wi-Fi 環境で数分待ってください。それでも終わらない場合はキャッシュが壊れている可能性があるため、アプリを削除して入れ直してください。

**クラウド文字起こしが完了しないまま止まる**

原因：App Switcher でアプリカードを上にスワイプして終了させた可能性があります。iOS はこの操作でバックグラウンド転送を強制的にキャンセルします。
対処：クラウド方式の実行中はアプリを強制終了しないでください。ホーム画面に戻る・他のアプリに切り替える・画面をロックする操作なら問題ありません。

**「録音を終了しました」と表示されて録音が止まる**

原因：電話に出たときや Siri を使ったときなどに、iOS が録音を中断しました。
対処：中断した時点までの録音は一覧に保存されています。続きは新しい録音として始めてください。着信を画面上部のバナーで表示する設定にしておくと、電話に出ない限り録音は続きます。

**共有シートに MPMM が出てこない**

原因：共有しようとしているファイルが音声形式ではありません。
対処：MPMM の共有シート拡張は音声ファイル（`public.audio` 準拠）1件のみを受け付けます。

**共有シートで「追加」を押しても録音が増えない**

原因：App Group が設定されていません。
対処：`MPMM` と `MPMMShareExtension` の両方のターゲットで App Group（`group.com.hoshikenta.MPMM`）を有効にしてください。詳細は [`MPMM_setup.md`](./design/MPMM_setup.md) の 2-8 を参照してください。

**共有シートの確認画面にファイル名が出ない**

原因：MPMM を開いたままだと、メモリ不足で拡張機能のプロセスが iOS に終了させられることがあります（WhisperKit のモデルが常駐しているため）。
対処：MPMM を一度閉じてから共有してください。既知の制約として受け入れており、修正の予定はありません。

**`⌘U` でのテスト実行が失敗する / 終わらない**

原因：iPhone が Wi-Fi 経由で Xcode に接続されています。テストランナーとの通信は USB 接続を前提としています。
対処：USB ケーブルで接続してから実行してください。

---

## 制約と未対応の機能

このアプリは自分ひとりで使うことを前提に、意図的に機能を絞っています。

- **日本語専用**：他の言語の文字起こし・要約には対応しません
- **端末内で完結**：iCloud や外部ストレージへの同期・バックアップは行いません
- **単一ユーザー**：ログインもアカウント管理もありません
- **話者分離なし**：誰の発言かの区別はつきません
- **リアルタイム文字起こしなし**：録音を止めてからのバッチ処理のみです

### Apple Watch アプリ（保留中）

Watch 単体で録音して iPhone に同期する機能を実装しましたが、**動作しないため保留にしています**。Apple Watch Series 3（watchOS 8.8）と iOS 17 以降の iPhone の組み合わせで、WatchConnectivity のペアリングが成立しないという既知の相性問題に当たったためです。

コードと設計書はそのまま残してあります。代わりに、Watch 標準のボイスメモで録音して共有シートから取り込む流れ（[使い方](#他のアプリの録音を取り込む)参照）を用意しています。

---

## ドキュメント

| ファイル | 内容 |
|---|---|
| [`MPMM_requirements.md`](./design/MPMM_requirements.md) | 機能要件（FR）・非機能要件（NF） |
| [`MPMM_architecture.md`](./design/MPMM_architecture.md) | 技術スタック・システム構成・Core Data スキーマ |
| [`MPMM_basic_design.md`](./design/MPMM_basic_design.md) | 画面仕様・データモデル・エラー定義 |
| [`MPMM_detailed_design.md`](./design/MPMM_detailed_design.md) | 実装レベルの詳細設計 |
| [`MPMM_setup.md`](./design/MPMM_setup.md) | セットアップの全手順とチェックリスト |

---

## ライセンス

MIT License

