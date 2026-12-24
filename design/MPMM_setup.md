# セットアップガイド

> **プロジェクト名**：MPMM（My Personal Meeting Minutes）
> **対象フェーズ**：Phase 1（MVP）のみ
> **このドキュメントの用途**：開発着手前の環境構築・各種サービスの設定手順をまとめたガイド。初回セットアップ時に上から順に実施する。
> **関連ドキュメント**：
> - `MPMM_requirements.md`（機能要件・非機能要件）
> - `MPMM_architecture.md`（技術スタック・システム構成・ディレクトリ構成・環境変数）
> - `MPMM_basic_design.md`（画面仕様・モック実装指示 ※セットアップ完了後に作成）

---

## ⚠️ 開発着手前チェックリスト

### 🔑 A. APIキー・認証情報の取得

| # | 確認項目 | 取得場所 | 保存先 | 完了 |
|---|---|---|---|---|
| A-1 | Gemini APIキーを取得済み | Google AI Studio → 「Get API key」→「APIキーを作成」 | アプリ設定画面（Keychain）で入力する | [ ] |

> ⚠️ **APIキーはコードにハードコードしない。アプリ内のSCR-04（設定画面）で入力し、Keychainに保存する。**

---

### 🍎 B. Apple ID・開発者設定の完了

| # | 確認項目 | 完了 |
|---|---|---|
| B-1 | XcodeにApple IDを登録済み（Xcode → Settings → Accounts → 「+」でApple IDを追加） | [ ] |
| B-2 | Personal Team（無料）または Apple Developer Program（有料・年額）のいずれかを選択済み | [ ] |

> ⚠️ **Personal Team（無料）の場合、署名の有効期限は7日間。7日ごとにXcodeから再インストールが必要。長期利用には Apple Developer Program（有料）を推奨。**

---

### 📱 C. iPhone実機の準備完了

| # | 確認項目 | 完了 |
|---|---|---|
| C-1 | iPhoneをMacにUSBケーブルで接続済み | [ ] |
| C-2 | iPhoneでDeveloper Modeを有効化済み（設定 → プライバシーとセキュリティ → デベロッパーモード → ON） | [ ] |
| C-3 | iPhoneで「このコンピュータを信頼」を承認済み | [ ] |
| C-4 | iPhoneがXcode上の Device リストに表示されていることを確認済み | [ ] |

> ⚠️ **Developer ModeはiOS 16以上で必要。有効化後にiPhoneの再起動が求められる場合がある。**

---

### 🖥️ D. Xcodeプロジェクトの構築完了

| # | 確認項目 | 完了 |
|---|---|---|
| D-1 | Xcode 16.0以上がインストール済み（`xcodebuild -version` で確認） | [ ] |
| D-2 | Xcodeプロジェクト（MPMM）を新規作成済み（テンプレート：iOS App、Interface：SwiftUI、Language：Swift、Use Core Data：✅） | [ ] |
| D-3 | Deployment Targetを iOS 17.0 に設定済み（Project → MPMM → Deployment Info）。ライブアクティビティのインタラクティブボタン（FR-19）がiOS 17以降必須のため | [ ] |
| D-4 | WhisperKit を SPMで追加済み（File → Add Package Dependencies → `https://github.com/argmaxinc/WhisperKit`、バージョン：0.9.0以上） | [ ] |
| D-5 | swift-markdown-ui を SPMで追加済み（同上 → `https://github.com/gonzalezreal/swift-markdown-ui`、バージョン：2.3.0以上） | [ ] |
| D-6 | Info.plistに必要な3項目を設定済み（下記「2. Xcodeプロジェクト設定手順」参照） | [ ] |
| D-7 | Signing & CapabilitiesでBackground Modes（Audio, AirPlay, and Picture in Picture）を有効化済み | [ ] |
| D-8 | URL Typesが空である（`mpmm` を登録していない。下記2-3参照） | [ ] |
| D-9 | Widget Extension ターゲット（MPMMWidget）を追加済み（File → New Target → Widget Extension、Include Configuration App Intent：❌） | [ ] |
| D-10 | `MPMM` ターゲットの Build Settings で `SWIFT_ACTIVE_COMPILATION_CONDITIONS` に `APP_TARGET` を追加済み（下記2-6参照） | [ ] |
| D-11 | Share Extension ターゲット（MPMMShareExtension）を追加済み（下記2-7参照） | [ ] |
| D-12 | App Group（`group.com.hoshikenta.MPMM`）を `MPMM`・`MPMMShareExtension` の両ターゲットで有効化済み（下記2-8参照） | [ ] |
| D-13 | ビルドが成功することを確認済み（⌘B でエラーなし） | [ ] |
| D-14 | iPhoneへの実機インストールが成功することを確認済み（⌘R でアプリが起動する） | [ ] |

> ⚠️ **D-10が未完了だと、Widget Extension側のビルドが必ず失敗する。** `RecordingControlIntents.swift` はWidget Extensionにもコンパイルされるが、その中で参照する `AudioRecorderService` 等はメインアプリにしか存在しないため、`#if APP_TARGET` での切り分けが効かないとコンパイルエラーになる。

> ⚠️ **D-12が未完了だと、FR-21（共有シート経由のインポート）が無言で失敗する。** 共有シートに「MPMM」は表示されるが、拡張機能とメインアプリでファイルを受け渡す共有領域がないため、「追加」を押しても録音が増えない。

---

### ✅ 着手OKの条件

**上記 A〜D の全項目が完了してから、実装を開始すること。**

特に以下の3点が未完了の場合、FR-01（録音）・FR-04（文字起こし）・FR-05（要約）がすべて動作しない：
- B-1（Apple ID未登録）→ 実機へのインストール不可
- C-2（Developer Mode未有効化）→ 実機へのインストール不可
- D-7（Background Modes未設定）→ バックグラウンド録音が即座に停止する

---

## 1. Gemini APIキーの取得手順

1. [https://aistudio.google.com/apikey](https://aistudio.google.com/apikey) にアクセスする
2. Googleアカウントでサインインする
3. **「APIキーを作成」** をクリックする
4. プロジェクトを選択（または「新しいプロジェクトでAPIキーを作成」）する
5. 表示されたAPIキー文字列（`AIza...` で始まる）をメモする
   - → アプリ内のSCR-04（設定画面）の「Gemini APIキー」欄に入力する（Keychainに保存される）
   - ⚠️ **APIキーはどこにも貼り付けない。Xcode・コード・Git管理ファイルへの記録は禁止。**
6. 動作確認：[https://aistudio.google.com/](https://aistudio.google.com/) のPlaygroundでAPIキーを使ったリクエストが成功することを確認する

---

## 2. Xcodeプロジェクト設定手順

### 2-1. Info.plistへの3項目追加

Xcodeで `MPMM` ターゲット → **Info** タブ → 「+」で以下を追加する：

| Key | Type | Value |
|---|---|---|
| `NSMicrophoneUsageDescription` | String | `マイクを使用して会議を録音します` |
| `UIBackgroundModes` | Array | Item 0: `audio` |
| `NSSupportsLiveActivities` | Boolean | `YES`（ライブアクティビティ・FR-19に必須） |

### 2-2. Background Modes の有効化

1. `MPMM` ターゲット → **Signing & Capabilities** タブ
2. **「+ Capability」** をクリック → `Background Modes` を追加する
3. `Audio, AirPlay, and Picture in Picture` にチェックを入れる

### 2-3. URL Types は追加しない

`MPMM` ターゲット → **Info** タブ → **URL Types** は空のままにする。`mpmm` を登録すると、他のアプリやWebページから録音を始められるため（FR-11）。ウィジェットからの起動に登録は使わない。

### 2-4. Widget Extension ターゲットの追加

1. **File → New → Target** → `Widget Extension` を選択する
2. Product Name: `MPMMWidget`
3. Include Configuration App Intent: **チェックを外す**
4. **Activate "MPMMWidget" scheme?** → **Activate** をクリックする
5. 追加後、`MPMMWidget` ターゲット → General → Deployment Target を `17.0` に設定する
6. `MPMMWidget/RecordingLiveActivityWidget.swift` を `MPMMWidget` ターゲットに追加する（FR-19）
7. `MPMM/Activity/RecordingActivityAttributes.swift` と `MPMM/Activity/RecordingControlIntents.swift` を、`MPMM`・`MPMMWidget` の**両方**のターゲットに追加する

> ⚠️ 手順7の「両方のターゲットに追加」は必須。ライブアクティビティは2つのプロセスから同じ型を参照するため、片方だけだと実行時に表示されない。

### 2-5. SPMパッケージの追加

1. **File → Add Package Dependencies**
2. 検索バーに `https://github.com/argmaxinc/WhisperKit` を入力 → **Add Package**
   - バージョン：`Up to Next Major Version`・`0.9.0`
   - ターゲット：`MPMM`（MPMMWidgetには不要）
3. 同様に `https://github.com/gonzalezreal/swift-markdown-ui` を追加
   - バージョン：`Up to Next Major Version`・`2.3.0`
   - ターゲット：`MPMM`

### 2-6. APP_TARGET コンパイルフラグの追加

`RecordingControlIntents.swift` はWidget Extensionにもコンパイルされるが、その `perform()` が参照する `AudioRecorderService`・`PersistenceController` はメインアプリにしか存在しない。`#if APP_TARGET` で切り分けているため、このフラグの設定が必要になる。

1. `MPMM` ターゲット → **Build Settings** タブ
2. 検索バーに `Active Compilation Conditions` と入力する
3. Debug・Release の両方に `APP_TARGET` を追加する
4. ⚠️ `MPMMWidget` ターゲットには**追加しない**（追加すると切り分けの意味がなくなりビルドが失敗する）

### 2-7. Share Extension ターゲットの追加（FR-21）

1. **File → New → Target** → `Share Extension` を選択する
2. Product Name: `MPMMShareExtension`
3. **Activate "MPMMShareExtension" scheme?** → **Activate** をクリックする
4. Xcodeが自動生成した `MainInterface.storyboard`（`Base.lproj/` フォルダごと）を削除する
   - 標準テンプレートの `SLComposeServiceViewController` は使わず、SwiftUI画面をホストする素の `UIViewController` を使うため
5. `MPMMShareExtension/ShareViewController.swift`・`ShareExtensionView.swift` をターゲットに追加する
6. `MPMM/Services/PendingImportService.swift` を `MPMM`・`MPMMShareExtension` の**両方**のターゲットに追加する
   - App Group識別子の定義を2箇所に書かないため。メインアプリ専用の処理は `#if APP_TARGET` で除外されている
7. `MPMMShareExtension` の `Info.plist` を以下のように設定する

| キー | 値 |
|---|---|
| `NSExtension` > `NSExtensionPointIdentifier` | `com.apple.share-services` |
| `NSExtension` > `NSExtensionPrincipalClass` | `$(PRODUCT_MODULE_NAME).ShareViewController` |
| `NSExtension` > `NSExtensionAttributes` > `NSExtensionActivationRule` | `public.audio` 準拠のアイテムを1件のみ受け付ける述語（詳細は detailed_design.md 10-1節） |
| `NSExtensionMainStoryboard` | **削除する**（手順4でstoryboardを消したため） |

> ⚠️ `NSExtensionMainStoryboard` を消さずに `NSExtensionPrincipalClass` を追加すると、storyboardの読み込みが優先されて拡張機能が起動時にクラッシュする。

### 2-8. App Group の有効化（FR-21）

`MPMM` と `MPMMShareExtension` の**両方**で同じ操作を行う。

1. ターゲット → **Signing & Capabilities** タブ
2. **「+ Capability」** → `App Groups` を追加する
3. **「+」** をクリックし `group.com.hoshikenta.MPMM` を入力する
4. 両ターゲットでチェックが入っていることを確認する

用途は `PendingImports/`（拡張機能が受け取った音声ファイルの一時置き場）の共有だけに限定している。Core Data本体と `Documents/recordings/`（確定済みの録音）は共有コンテナに移していない（既存データへの影響を避けるため）。

### 2-9. Apple Watch ターゲット（FR-20・⚠️ 保留中）

Watchアプリターゲット（`MPMM Watch App`）はプロジェクトに存在するが、**開発は保留中**。実機（Apple Watch Series 3 / watchOS 8.8）とiOS 17以降のiPhoneの組み合わせで、WCSessionのペアリングが成立しない既知の相性問題に当たったため。

新規セットアップ時にこのターゲットは不要。ビルドの妨げにはならないので、そのまま残しておいてよい。

---

## 3. 動作確認手順

### 3-1. 事前準備

```
1. iPhoneをMacにUSBで接続する
2. Xcodeで実行ターゲットをiPhone（実機）に切り替える（シミュレーターでは録音・WhisperKitが正常動作しない）
3. ⌘R でアプリをビルド・インストールして起動する
4. SCR-04（設定画面）を開き、Gemini APIキーを入力して「保存」をタップする
```

> ⚠️ **WhisperKitのモデルは初回起動時にダウンロードされる（small: ~150MB、medium: ~500MB）。Wi-Fi接続の状態で起動すること。ダウンロード中は「モデルを準備中...」が表示される。**

---

### 3-2. 動作確認チェック

| # | 対応FR | 確認内容 | 期待結果 |
|---|---|---|---|
| 1 | FR-00 | iPhoneでアプリを初回起動する（Wi-Fi接続状態） | 「モデルを準備中...（openai_whisper-small）」オーバーレイが表示され、モデルダウンロード完了後にSCR-01（録音一覧）が表示される |
| 2 | FR-01 | SCR-01の「+」ボタンをタップする | マイク権限ダイアログが表示される。「OK」をタップするとSCR-03（録音中画面）に遷移し、波形アニメーションと経過時間（00:00:00）が表示される |
| 3 | FR-01（異常系） | iPhoneの「設定 → MPMM → マイク」をOFFにした状態で「+」ボタンをタップする | 「マイクの使用を許可してください」アラートが表示され、「設定を開く」ボタンで設定アプリに遷移できる。録音は開始しない |
| 4 | FR-01・FR-11 | ホーム画面にMPMMウィジェット（Small）を追加してマイクボタンをタップする | MPMMアプリが起動してSCR-03（録音中画面）が表示され、即座に録音が開始される。アプリを終了した状態と、開いている状態の両方で確認する |
| 4-2 | FR-11（外部からの起動） | Safariのアドレス欄に `mpmm://startRecording` を入力して開く | MPMMは開かず、録音も始まらない |
| 5 | FR-02 | 10秒以上録音後、停止ボタンをタップする | SCR-01に遷移し、「録音 yyyy/MM/dd HH:mm」タイトルとステータスバッジ「未処理」のセルが先頭に追加される |
| 6 | FR-02（自動文字起こしON） | 設定で「自動文字起こし」をONにした状態で録音を停止する | SCR-03上に「文字起こし中...」ProgressViewが表示され、完了後SCR-02（録音詳細）の「文字起こし」タブにテキストが表示される |
| 7 | FR-02（異常系：録音0秒） | 「+」ボタンをタップして即座に停止ボタンをタップする | 「録音データがありません」アラートが表示される。SCR-01の一覧にセルは追加されない |
| 8 | FR-03 | 複数の録音を行った後SCR-01を確認する | 録音が新しい順（createdAt降順）でリスト表示され、各セルにタイトル・日時・再生時間・ステータスバッジが表示される |
| 9 | FR-03（空状態） | 全録音を削除した後SCR-01を確認する | 「録音がありません」テキストと案内メッセージが表示される |
| 10 | FR-04（手動） | 文字起こし未実行の録音のSCR-02を開き「文字起こしを開始」ボタンをタップする | 「文字起こし中...」ProgressViewが表示され、完了後に文字起こしテキストが「文字起こし」タブに表示される。ステータスバッジが「文字起こし済み」（緑）になる |
| 11 | FR-04（再実行） | 文字起こし済みの録音で再度「文字起こしを開始」をタップする | 既存テキストが新しい文字起こし結果で上書きされる。「編集済み」バッジが消える（isEdited: false にリセット） |
| 12 | FR-05（手動） | 文字起こし済み録音のSCR-02で「要約を開始」ボタンをタップする | 「要約中...」ProgressViewが表示され、完了後に「要約」タブに議事録スタイル（# 議事録 / ## 概要 / ## 議題 / ## 決定事項 / ## アクションアイテム）のMarkdownが表示される。ステータスバッジが「要約済み」（紫）になる |
| 13 | FR-05（異常系：APIキー未設定） | 設定画面でAPIキーを空にした状態で「要約を開始」をタップする | 「Gemini APIキーが未設定です」アラートが表示される。「設定を開く」をタップするとSCR-04に遷移する |
| 14 | FR-05（異常系：ネットワークなし） | iPhoneを機内モードにした状態で「要約を開始」をタップする | 赤いエラーバナー「要約に失敗しました（エラーコード: ...）。もう一度試してください。」と「再試行」ボタンが表示される |
| 15 | FR-06 | 文字起こし済み録音のSCR-02で再生ボタンをタップする | 録音音声が再生され、「01:23 / 12:34」形式の再生時間とシークバーが更新される |
| 16 | FR-06 | 再生中にシークバーをドラッグする | ドラッグした位置から再生が継続する |
| 17 | FR-06 | 再生中に一時停止ボタンをタップする | 再生が一時停止し、再度タップで同じ位置から再開する |
| 18 | FR-07 | SCR-02で「文字起こし」「要約」タブを切り替える | 各タブに対応するコンテンツ（テキスト / Markdownレンダリング）が正しく表示される |
| 19 | FR-07（未実行状態） | 文字起こし未実行の録音のSCR-02を開く | 「文字起こし」タブに「文字起こしが未実行です。」と「文字起こしを開始」ボタンが表示される。「要約」タブに「先に文字起こしを実行してください。」が表示される |
| 20 | FR-08 | 文字起こしタブの「編集」ボタンをタップしてテキストを修正し「保存」をタップする | 修正されたテキストが保存され、「編集済み」バッジが表示される |
| 21 | FR-08（異常系：空文字） | 編集画面でテキストを全削除する | 「保存」ボタンがdisabled（グレー）になり、タップしても保存されない |
| 22 | FR-09（コピー） | 「文字起こし」タブの「コピー」ボタンをタップする | ボタンラベルが「コピーしました ✓」に変わり、2秒後に「コピー」に戻る。クリップボードにテキストが入っている（メモ等に貼り付けて確認） |
| 23 | FR-09（共有） | 「要約」タブの「共有」ボタンをタップする | iOSシェアシートが表示され、メモ・メール・AirDrop等の共有先が選択できる |
| 24 | FR-10 | 設定画面で「自動文字起こし」をOFFにする | 「自動要約」トグルがdisabled（グレー）になり、「自動文字起こしが無効です」の説明テキストが表示される |
| 25 | FR-10 | 設定画面で「文字起こしモデル」をmediumに切り替えて録音・文字起こしを実行する | mediumモデルがダウンロード（未取得の場合）・ロードされ、文字起こしが実行される（smallより処理時間が長くなることを確認） |
| 26 | FR-12 | SCR-01でセルを左スワイプして「削除」をタップする | 「録音を削除しますか？」確認アラートが表示される。「削除」をタップすると一覧からセルが消える。音声ファイルもDocumentsから削除されていることをFilesアプリで確認する |
| 27 | FR-12（SCR-02から） | SCR-02のナビゲーションバーのゴミ箱アイコンをタップして削除する | 確認アラート後、SCR-01に遷移し当該録音がリストから消える |
| 28 | FR-00（モデル変更時） | 設定でsmall→mediumに変更後、次回文字起こし時にmediumモデルが使われることを確認する | 「モデルを準備中...（openai_whisper-medium）」が表示され（未DLの場合）、文字起こし結果がsmallより精度高く出力される（同一音声で比較） |

---

### 3-3. バックグラウンド録音の確認（FR-01・FR-02）

```
1. 録音を開始する（SCR-03が表示されている状態）
2. ホームボタンを押してアプリをバックグラウンドへ移行する
3. 30秒以上待つ
4. アプリを前面に戻す
5. 期待結果：録音が継続しており、経過時間がバックグラウンド中も加算されていること
6. 停止ボタンをタップして録音を終了する
7. 期待結果：音声ファイルが正しく保存されており、文字起こしが実行できること
```

---

### 3-4. 精度確認（FR-04 文字起こし精度の実測）

実際の使用音声で精度を確認してから、本格的な利用を開始することを推奨する。

```
推奨テスト手順：
1. 「smallモデル」で自分の音声を1〜2分録音して文字起こしを実行する
2. 同じ音声を「mediumモデル」で文字起こしして結果を比較する
3. 固有名詞・専門用語が正しく認識されるか確認する
4. 精度に不満がある場合はmediumモデルを常用モデルに設定する
```
