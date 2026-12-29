# セットアップガイド

> **プロジェクト名**：MPMM（My Personal Meeting Minutes）
> **対象フェーズ**：Phase 1（MVP）のみ
> **このドキュメントの用途**：開発着手前の環境構築・各種サービスの設定手順をまとめたガイド。初回セットアップ時に上から順に実施する。
> **使う場面**：リポジトリを取得して動かすだけなら、`README.md` の「セットアップ」で足りる（Xcodeの設定はプロジェクトに含まれている）。この文書は、Xcodeの設定をゼロから作り直すときと、動作を一通り確かめるときに使う。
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
| D-4 | WhisperKit を SPMで追加済み（File → Add Package Dependencies → `https://github.com/argmaxinc/argmax-oss-swift`、バージョン：0.9.4に固定） | [ ] |
| D-5 | swift-markdown-ui を SPMで追加済み（同上 → `https://github.com/gonzalezreal/swift-markdown-ui`、バージョン：2.0.0以上） | [ ] |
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
| `NSMicrophoneUsageDescription` | String | `会議の録音にマイクを使用します。` |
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
2. 検索バーに `https://github.com/argmaxinc/argmax-oss-swift` を入力 → **Add Package**（製品は `WhisperKit` を選ぶ）
   - バージョン：`Exact Version`・`0.9.4`
   - ターゲット：`MPMM`（MPMMWidgetには不要）
3. 同様に `https://github.com/gonzalezreal/swift-markdown-ui` を追加
   - バージョン：`Up to Next Major Version`・`2.0.0`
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

> ⚠️ **WhisperKitのモデル（`openai_whisper-large-v3_turbo`・約954MB）は初回起動時にダウンロードされる。Wi-Fi接続の状態で起動すること。ダウンロード中は「音声認識モデルを準備中...」が表示される。**

---

### 3-2. 動作確認チェック

| # | 対応FR | 確認内容 | 期待結果 |
|---|---|---|---|
| 1 | FR-00 | iPhoneでアプリを初回起動する（Wi-Fi接続状態） | 「音声認識モデルを準備中...」オーバーレイが表示され、モデルダウンロード完了後にSCR-01（録音一覧）が表示される。2回目以降の起動ではオーバーレイは出ない |
| 2 | FR-01 | SCR-01の下にある赤い録音ボタンをタップする | マイク権限ダイアログが表示される。「OK」をタップするとSCR-03（録音中画面）に遷移し、「録音中」、経過時間（00:00:00）、波形が表示される |
| 2-2 | FR-01（波形） | 録音中に、話す・黙る・話すを繰り返す | 話している間だけ波形が立ち、黙っている間は点になる |
| 2-3 | FR-01（破棄） | 録音中に「破棄」をタップする | 「この録音を破棄しますか？」が表示される。「録音を続ける」で録音が続き、「保存して終了」で保存され、「破棄する」で一覧に残らない |
| 3 | FR-01（異常系） | iPhoneの「設定 → MPMM → マイク」をOFFにした状態で録音ボタンをタップする | 「マイクの使用を許可してください」アラートが表示され、「設定を開く」ボタンで設定アプリに遷移できる。録音は開始しない |
| 4 | FR-01・FR-11 | ホーム画面にMPMMウィジェット（Small。黒い背景に赤い丸）を追加してタップする | MPMMアプリが起動してSCR-03（録音中画面）が表示され、即座に録音が開始される。アプリを終了した状態と、開いている状態の両方で確認する |
| 4-2 | FR-11（外部からの起動） | Safariのアドレス欄に `mpmm://startRecording` を入力して開く | MPMMは開かず、録音も始まらない |
| 5 | FR-02（方法の選択OFF） | 設定で「録音後に文字起こしの方法を選ぶ」をOFFにし、10秒以上録音後、「停止して保存」をタップする | SCR-01に戻り、「今日」の見出しの先頭に「10:15の録音」のような名前とステータスバッジ「未処理」のセルが追加される |
| 5-2 | FR-14（停止直後の名前） | 「録音後に文字起こしの方法を選ぶ」をONにして録音を止め、名前を入力するか、最近付けた名前をタップして「あとで」をタップする | 一覧に、付けた名前で表示される。空のままなら「10:15の録音」のような表示になる |
| 6 | FR-02・FR-16（方法の選択ON） | 設定で「録音後に文字起こしの方法を選ぶ」をONにした状態で録音を停止し、方式選択シートで「オンデバイスで実行」をタップする | シートが閉じてSCR-01に戻り、セルのステータスバッジが「文字起こし中」になる。完了後、SCR-02（録音詳細）の「文字起こし」タブにテキストが表示される |
| 7 | FR-02（異常系：録音0秒） | 録音ボタンをタップして即座に「停止して保存」をタップする | 「録音データがありません」アラートが表示される。SCR-01の一覧にセルは追加されない |
| 8 | FR-03 | 複数の録音を行った後SCR-01を確認する | 録音が「今日」「昨日」「今週」「先週」「yyyy年M月」の見出しに分かれ、新しい順に表示される。各セルに名前・日時・録音時間・ステータスバッジが表示される |
| 8-2 | FR-03（検索） | 検索欄に、録音の名前の一部を入力する | 名前に含まれる録音だけが表示される。当てはまるものがなければ「検索結果なし」が表示される |
| 9 | FR-03（空状態） | 全録音を削除した後SCR-01を確認する | 「録音がありません」テキストと案内メッセージが表示される |
| 10 | FR-04・FR-16（手動） | 文字起こし未実行の録音のSCR-02を開き「文字起こしを始める」ボタンをタップし、方式選択シートで「オンデバイスで実行」をタップする | 段階の表示と「文字起こししています」が表示され、完了後に文字起こしテキストが「文字起こし」タブに表示される。ステータスバッジが「文字起こし済み」（緑）になる（自動要約がONの場合は続けて要約が始まる） |
| 12 | FR-05（手動） | 自動要約をOFFにし、文字起こし済み録音のSCR-02の「要約」タブで形式「標準」を選び、「要約を作る」ボタンをタップする | 段階の表示と「要約しています」が表示され、完了後に「要約」タブに、内容に応じた形式（会議・作業説明・講演・インタビュー・ブレスト・一般メモの6種類）のMarkdownが表示される。ステータスバッジが「要約済み」（紫）になる |
| 12-2 | FR-05（形式の選択） | 自動要約をONにして録音を止め、「要約の形式」で「要点だけ」を選んで実行する。次の録音では「詳しい記録」を選ぶ | それぞれ選んだ形式の見出しで要約される。次にシートを開くと「詳しい記録」が最初から選ばれている |
| 12-3 | FR-05（作り直し） | 要約済みの録音で「…」→「別の形式で作り直す」→ 形式を選び、「作り直す」をタップする | 確認の後、要約が選んだ形式に置き換わる |
| 12-4 | FR-05（作り直しの失敗） | 機内モード（Wi-FiもOFF）にして12-3を行う | 要約の上に「作り直せませんでした」が表示され、今の要約とステータスバッジ「要約済み」が残る。結果が出る前に一覧へ戻り、開き直しても表示される |
| 12-5 | FR-17・FR-05（途中で切れた返事） | 手では起こせないため、自動テスト（`CutOffReplyTests`）で確かめる | 文字起こしは途中までの文章と案内が残り、自動では要約されない。要約は前のものが残る |
| 12-6 | FR-22（オンデバイス） | 5分以上の録音をオンデバイスで文字起こしし、SCR-02とSCR-01を見る | 0%から始まり、「約」の付かない%が進む。しばらくすると残り時間が出る。一覧も「文字起こし中 {N}%」になる |
| 12-7 | FR-22（クラウドと要約） | 同じ録音をクラウドで文字起こしし、続く要約まで見る | 「約{N}%」が進み、要約でまた0%から始まる。途中でほかのアプリに切り替えて戻っても、表示が続く |
| 13 | FR-05（異常系：APIキー未設定） | APIキーを一度も保存していない状態で「要約を作る」をタップする（空のキーは保存できないため、保存後には試せない） | 「Gemini APIキーが未設定です」アラートが表示される。「設定を開く」をタップするとSCR-04が開く |
| 14 | FR-05（異常系：ネットワークなし） | iPhoneを機内モード（Wi-FiもOFF）にした状態で「要約を作る」をタップする | 「要約できませんでした」「ネットワーク接続を確認し、もう一度試してください。」と「もう一度試す」ボタンが表示される |
| 15 | FR-06 | 録音のSCR-02で再生ボタンをタップする | 録音音声が再生され、シークバーと、その左下の現在の位置（例：01:23）が更新される。右下には全体の長さ（例：12:34）が表示される |
| 16 | FR-06 | 再生中にシークバーをドラッグする | ドラッグした位置から再生が継続する |
| 17 | FR-06 | 再生中に一時停止ボタンをタップする | 再生が一時停止し、再度タップで同じ位置から再開する |
| 17-2 | FR-06 | 15秒戻す・15秒進めるボタンをタップする | 再生位置が15秒動く。先頭より前、末尾より後ろには出ない |
| 18 | FR-07 | SCR-02で「文字起こし」「要約」タブを切り替える | 各タブに対応するコンテンツ（テキスト / Markdownレンダリング）が正しく表示される |
| 19 | FR-07（未実行状態） | 文字起こし未実行の録音のSCR-02を開く | 「文字起こし」タブに「まだ文字起こししていません」と「文字起こしを始める」ボタンが表示される。「要約」タブに「まだ要約できません」が表示される |
| 19-2 | FR-07（開いたときのタブ） | 要約済みの録音を開く | 「要約」タブが最初に表示される |
| 20 | FR-08 | 文字起こしタブの「編集」ボタンをタップしてテキストを修正し「保存」をタップする | 修正されたテキストが保存され、「編集済み」が表示される |
| 20-2 | FR-08（破棄の確認） | テキストを修正し、「キャンセル」をタップする。続けて、シートを下へ払う | 「直した内容を破棄しますか？」が表示される。「編集を続ける」で修正が残る。下へ払っても閉じない |
| 21 | FR-08（異常系：空文字） | 編集画面でテキストを全削除する | 「保存」ボタンがdisabled（グレー）になり、タップしても保存されない。何も直していないときも同じ |
| 22 | FR-09（コピー） | 「文字起こし」タブの「コピー」ボタンをタップする | ボタンラベルが「コピー済み」に変わり、2秒後に「コピー」に戻る。クリップボードにテキストが入っている（メモ等に貼り付けて確認） |
| 22-2 | FR-09（要約のコピー） | 「要約」タブの「コピー」をタップし、Slack等に貼り付ける。次に長押しして「アクションだけコピー」を選ぶ | `##` や `|` のない読みやすい形で貼り付く。長押しでは、アクションアイテムだけが貼り付く |
| 23 | FR-09（共有） | 「要約」タブの「共有」ボタンをタップする | iOSシェアシートが表示され、メモ・メール・AirDrop等の共有先が選択できる |
| 24 | FR-10 | 設定画面で「録音後に文字起こしの方法を選ぶ」をOFFにする | 「文字起こしの後に自動で要約する」トグルがOFFになってdisabled（グレー）になり、「録音を止めても何も始まりません。文字起こしは、録音を開いて始めます。」の説明テキストが表示される |
| 26 | FR-12 | SCR-01でセルを左スワイプして「削除」をタップする | 「録音を削除しますか？」確認アラートが表示される。「削除」をタップすると一覧からセルが消える |
| 27 | FR-12（SCR-02から） | SCR-02のナビゲーションバーの「…」から「録音を削除」をタップして削除する | 確認アラート後、SCR-01に遷移し当該録音がリストから消える |

> 11・25・28は欠番。文字起こし済みの録音をもう一度文字起こしする操作と、文字起こしモデルの切り替えは、今のアプリに無いため削除した。

---

### 3-3. バックグラウンド録音の確認（FR-01・FR-02）

```
1. 録音を開始する（SCR-03が表示されている状態）
2. ホーム画面に戻ってアプリをバックグラウンドへ移行する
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
1. 1〜2分の録音を2件作る（同じ文章を読む）
2. 1件はオンデバイス、もう1件はクラウドで文字起こしする（クラウドは料金がかかる）
3. 固有名詞・専門用語が正しく認識されるかを比べる
4. 録音ごとに方式を選べるため、精度が要る録音ではよかったほうを選ぶ
```
