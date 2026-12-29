# 詳細設計書

> **プロジェクト名**：MPMM（My Personal Meeting Minutes）
> **対象フェーズ**：Phase 1（MVP）本実装用
> **このドキュメントの用途**：本実装（Core Data・Service・ViewModel・View）の設計の理由と、コードの場所をまとめた仕様書。
> **逆算元のファイル**：
> - `MPMM_basic_design.md`（データモデル・画面仕様・エラー定義）
> - `MPMM_requirements.md`（FR一覧・NF・エラー定義）
> - モックコード（MPMM/Views/・MPMM/MockData/）
> **関連ドキュメント**：
> - `MPMM_architecture.md`（技術スタック・ディレクトリ構成）
> **次のステップ**：このドキュメントと architecture.md を Claude Code に渡して本実装を開始する
>
> ⚠️ **コード例は載せない（2026-12-29から）**：この文書には、設計の理由、担当の分け方、コードの場所だけを書く。Swiftのコードを写すと、コードを変えるたびに古くなるため。説明がソースと食い違う場合は、ソースを正とする。以前のコード例は、Gitの `828fc98` の版にある。
>
> ⚠️ **ビルド環境注記**：architecture.md には「Xcode 16+」と記載があるが、現在の開発環境は Xcode 15.2（macOS 13.7.8）。
> **Deployment Target：iOS 17.0**（ユーザーの実機は iOS 26.5 のため、iOS 16 対応は不要）。iOS 17 以降の API（`AVAudioApplication`・`onChange` 2引数構文等）をそのまま使用すること。`#available(iOS 17, *)` の分岐は不要。

---

## 1. Core Data スキーマ

### 1-1. エンティティ定義（MPMM.xcdatamodeld）

Xcode の Core Data Editor で以下の通り設定する。NSManagedObject サブクラスの自動生成は **OFF**（Codegen: Manual/None）にし、手動で拡張ファイルを作成する。

> 表の「Optional」が No の属性は、コードで必ず値を入れるという意味。モデルの設定では、すべての属性がOptionalになっている（2026-12-29に確認）。

#### Recording エンティティ

| 属性名 | Core Data 型 | Optional | デフォルト値 | 説明 |
|---|---|---|---|---|
| `id` | UUID | No | なし（コードで UUID() を付与） | 主キー |
| `title` | String | No | なし | 「yyyy/MM/dd HH:mm」形式 |
| `filePath` | String | No | なし | Documents/recordings/{UUID}.m4a の絶対パス |
| `duration` | Double | No | `0.0` | 録音時間（秒）。停止後に更新 |
| `createdAt` | Date | No | なし（コードで Date() を付与） | 録音開始日時 |
| `status` | String | No | なし（コードで設定。空なら `idle` とみなす） | RecordingStatus の rawValue |
| `lastErrorDetail` | String | **Yes** | なし | 直近の失敗の詳細メッセージ（HTTPステータスコード等）。バックグラウンド経由の失敗（FR-17クラウド文字起こし・FR-18自動要約）はViewModelを経由しないため、詳細をここに残して `RecordingDetailView` のエラーの案内で表示する。処理の開始時と成功時に `nil` にする。やり直しに失敗して `transcribed`・`summarized` に戻すときは、理由を残す（2-5節・2-6節）（コードレビュー🟡1対応・2026-08-25追加） |

#### Transcription エンティティ

| 属性名 | Core Data 型 | Optional | デフォルト値 | 説明 |
|---|---|---|---|---|
| `id` | UUID | No | なし | 主キー |
| `recordingId` | UUID | No | なし | 対応する Recording の id |
| `text` | String | No | なし | 文字起こし結果テキスト |
| `createdAt` | Date | No | なし | 文字起こし実行日時 |
| `isEdited` | Boolean | No | なし（コードで `false` を設定） | 手動編集済みフラグ |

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

コード：`MPMM/Core/PersistenceController.swift`

Core Dataの入れ物を1つだけ作り（`shared`）、アプリ全体で同じ `viewContext` を使う。テストとプレビューは `inMemory: true` で作り、本物の保存先に触れない。

---

### 1-4. Recording+Extensions.swift

コード：`MPMM/Models/Recording+Extensions.swift`

3つのエンティティのクラスと、録音の削除・音声の場所・途中までの印をまとめる。

- **音声の場所は `audioFilePath` で読む**：アプリの更新で書類フォルダの場所が変わると、保存した絶対パスは古い場所を指す。記録された場所に無ければ、今の `recordings` にある同じ名前の音声を使う
- **削除は `deleteWithAssociatedData(in:pendingDeletions:)` を通す（FR-12）**：文字起こしと要約はIDだけで録音と結び付いているため、同じIDの行をまとめて消す。DBの保存が成功するまで音声を残し、音声を消せなければ行を戻す。途中で終了しても、目印（`.pending-deletions`）から次回起動時に再開する
- **`failTranscription(_:in:)` と `PartialTranscriptStore`**：2-6節
- 録音の長さは、一覧で時刻と並べても長さと分かるよう「12分34秒」のように単位を付ける（FR-03）

---

## 2. サービス層定義

### 2-1. KeychainService.swift

コード：`MPMM/Services/KeychainService.swift`

Gemini APIキーをKeychainに保存・読み取り・削除する（NF-02）。保存は、新しく足してみて、すでにあれば上書きする。

---

### 2-2. AudioRecorderService.swift

コード：`MPMM/Services/AudioRecorderService.swift`

録音中のファイルは、名前は `.m4a`、中身はADTSで書く（`recordingSettings`）。`stopRecording` は、長さを読む前に `RecordingFinalizer.finalize(_:)` でm4aへ直す（8-10節）。

- 停止・一時停止・再開は、対象の録音IDを受け取る。前の録音への遅れた操作が、次の録音に効かないようにするため
- `record()` が失敗したら、録音中と表示しない。再開に失敗したときも一時停止のままにし、録れていない時間を「録音中」と見せない
- 長さを読み込めなかったときは、録れていた秒数の控えを使う。0秒と扱うと、呼び出し元が録音を削除してしまう
- 音量は、-60dB〜0dBを0.0〜1.0に直して返す（波形の表示用）
- 着信がバナー表示なら、電話に出るまで録音を止めない設定にする。同じセッションを使う再生に残さないよう、停止時に戻す

---

### 2-3. AudioPlayerService.swift

コード：`MPMM/Services/AudioPlayerService.swift`

録音の再生・一時停止・位置の移動を行う（FR-06）。着信などでOSが再生を止めてもdelegateには通知されないため、割り込みの通知を受けて「再生中」の表示を戻す。

---

### 2-4. TranscriptionService.swift

コード：`MPMM/Services/TranscriptionService.swift`

モデルの準備（FR-00）は、保存済みのモデルがあれば通信しない。

- `WhisperKit(model:)` は、モデルが保存済みでも配布元（Hugging Face）へファイルの一覧を取りに行く。起動のたびに呼ぶと、返事が来るまでオーバーレイが出続け、圏外では必ず失敗する
- 準備に成功したら、保存先を書類フォルダからの相対パスで `UserDefaults` に覚える。キーにモデル名を含め、モデルを変えたときに古い保存先を使わない
- 次回は、覚えた保存先に必要なファイルが揃っていれば `modelFolder` を渡して作る。`load: false` を付けないと、起動時に約1GBの読み込みが始まる。読み込みは最初の文字起こしのときにWhisperKitが行う
- `isInitializing`（オーバーレイの表示条件）は、ダウンロードの呼び出し中だけ `true` にする
- 実行は `OnDeviceJobs` を通す。クラウドへの切り替え（`stop`）で止めた処理は `CancellationError` になり、結果もエラーも保存しない。結果を受け取った後は止められないので、結果の保存とクラウドへの送信が両方起きることはない
- 止めた処理が終わりきるまで、次の処理を待たせる。`progress` を2件で共有すると、進み具合の値が混ざるため
- 止めるのは `Task` の取り消しで行う。`callback` で `false` を返す方法は、WhisperKit 0.9.4が別々のスレッドから同じ辞書を書き換えるため使わない
- 処理中だけ `isIdleTimerDisabled` を `true` にする（FR-04）
- 結果の保存（`saveResult`）は、録音を取り直してから行う。処理中に録音が削除されていたら、結果もエラーも保存しない（FR-12）

---

### 2-4-1. TranscriptionService.swift 追加分（NF-08：処理時間の自己計測）

コード：`MPMM/Services/TranscriptionService.swift`・`MPMM/Services/TranscriptionEstimator.swift`

WhisperKitの文字起こしの呼び出しにかかった時間を計測し（モデルの準備は含めない）、`(録音時間, 処理時間)` のペアを直近5件まで `UserDefaults` に残す。処理中に録音が削除されたときは残さない。FR-16の推定時間表示（`TranscriptionEstimator`、3-3節参照）が参照する。

---

### 2-6. CloudTranscriptionService.swift（FR-17）

コード：`MPMM/Services/CloudTranscriptionService.swift`

background URLSessionを使い、アプリがバックグラウンド・終了状態でもGemini APIへの音声アップロードと結果取得を継続する。

#### 設計の要点

- `URLSessionConfiguration.background(withIdentifier: "com.hoshikenta.MPMM.cloudTranscription")` で構成したセッションを使う
- background URLSessionは `data(for:)` のようなasync/await便利APIを使えないため、`URLSessionDataDelegate` / `URLSessionTaskDelegate` を実装したデリゲートクラスでレスポンスを受け取る
- アプリ終了後に転送が完了した場合、iOSは `application(_:handleEventsForBackgroundURLSession:completionHandler:)`（`@UIApplicationDelegateAdaptor` 経由、4-2節参照）でアプリをバックグラウンド起動する。保存しておいた `completionHandler` は、セッションの `urlSessionDidFinishEvents(forBackgroundURLSession:)` デリゲートメソッド内で呼び出す
- デリゲートの処理は `delegateQueue: .main` で受け、`MainActor.assumeIsolated` の中でその場で行う。応答データの受け取り・結果の保存・イベント配信の完了を同じ直列キューに並べ、結果を保存し終える前に `completionHandler` を呼ばないため。`Task { @MainActor in }` で後回しにすると、この順番が保証されない
- **アップロード用一時ファイルは `NSTemporaryDirectory`（tmp）に置かない。** Appleの公式ドキュメント（File System Basics）およびDeveloper Forumsで明記されている通り、tmpディレクトリの内容はアプリがバックグラウンド・終了状態の間に消去される保証がある。background URLSessionは転送タイミングをOSが独自に決めるため、tmpに置いたファイルが実際の転送前に消え、アップロードが失敗する（実機テストで確認済み：完全終了していなくても軽いバックグラウンド化だけで断続的に失敗する事象の原因）。代わりに `Application Support/PendingUploads/` 配下の永続ディレクトリに書き出す
- **74MBを超える音声は、軽くしたコピーを送る（2026-12-23追加）**：Gemini APIの上限100MBはリクエスト全体にかかる。以前は変換前のサイズを100MBと比べていたため、約74〜100MBの録音がbase64への変換後に上限を超えていた。`AVAudioFile` と `AVAudioConverter` で少しずつ読み書きし、AAC・モノラル・16kHz・32kbpsのコピーを `PendingUploads` に作る。`AVAudioFile` は中身で形式を判定するため、拡張子が `.m4a` のWAV等（FR-21）も変換できる。コピーは送信用ファイルを作り終えたら削除し、途中でプロセスが終了した場合は起動時の掃除が回収する
- 音声の読み込みとbase64への変換は、メインスレッドの外で行う。長い録音では時間がかかるため。準備の間も `beginBackgroundTask` で守り、失敗したら必ず理由を残して「文字起こし中」のままにしない
- **議事録だけ（FR-23）も、同じ送信を使う**：指示文と保存先だけを変える。どちらの結果かは、送信の対応表ではなく録音ごとの印（`MinutesOnlyStore`）で見分ける。印は送信の前に保存するので、アプリの終了後に届いた結果にも使える。同じ録音の送信が2つ重ならないよう、画面で止める
- 送る形式（`mime_type`）は、名前ではなく先頭のバイトで決める。共有で取り込んだ音声（FR-21）は、中身がWAV等でも拡張子が `.m4a` になるため
- リクエストのJSONは `.withoutEscapingSlashes` を付けて書き出す。付けないとbase64の「/」が「\/」になり、約1.6%大きくなる
- アップロード用ファイルは転送完了（成功・失敗いずれも）後に `urlSession(_:task:didCompleteWithError:)` 内で削除する。taskIdentifierごとに `pendingFileURLs: [Int: URL]` で保持し、cleanup漏れを防ぐ
- **既知の制約（コードでは回避不可）**：ユーザーがApp Switcherでアプリカードを上にスワイプして完全終了させた場合、iOSはbackground URLSessionの転送を強制キャンセルする（`NSURLErrorCancelledReasonUserForceQuitApplication`）。これはOSの意図的な仕様であり、ホーム画面に戻る・他アプリへの単純な切り替え・画面ロックでは発生しない。`TranscriptionMethodSheetView` のクラウド選択カードに注意書きを表示する（3-4節参照）
- **`pendingTasks` はUserDefaultsに永続化する（コードレビュー🔴1対応）**：`pendingTasks`（taskIdentifier→recordingIdの対応表）はプロセスのメモリ上にしか存在しない。アプリが完全終了した状態で転送が完了すると、新しいプロセスの `pendingTasks` は空になり、どのRecordingへの結果か判別できず結果が握りつぶされる。taskを開始した時点でこの対応表もUserDefaultsに書き出し、`reattachSession()` で読み戻す
- **`PendingUploads` はiCloudバックアップから除外する（コードレビュー🔴4対応・NF-02）**：一時ファイルにはbase64エンコードした音声データが含まれるため、`Documents/recordings/` の音声本体と同様に `isExcludedFromBackup` を設定する
- **起動時に孤立した一時ファイルを掃除する（コードレビュー🟡4対応）**：転送完了イベントが二度と届かなかった場合、`PendingUploads` 内のファイルが残り続ける（`pendingFileURLs` はプロセスをまたいで永続化されないため、精密な削除ができない）。名前がUUIDの通常のファイルで、作成から1時間以上経過したものを孤立とみなして削除する `cleanupOrphanedPendingUploads()` を用意し、アプリ起動時に呼び出す（4-2節参照）
- **録音を削除したら送信を取り消す（FR-12・2026-12-24追加）**：送信はOSに預けてあり、録音を消しても止まらない。`cancelOrphanedUploads(context:)` が、録音がもう無く、まだ送り終えていないタスクを `cancel()` する。削除の成功後と起動時に呼ぶ。IDを指定して止める形にしないのは、削除の直後にアプリが終了した場合も、起動時に同じ処理で拾えるようにするため。送り終えたかどうかは `countOfBytesSent` と `countOfBytesExpectedToSend` で判断する。録音の有無を読めなかったときは取り消さない。取り消しでも `urlSession(_:task:didCompleteWithError:)` が呼ばれるため、送信用ファイルと対応表の片付けは既存の処理が行う
- **`context` をプロパティとして保持しない（コードレビュー🟡2対応）**：以前は `transcribe()` で受け取った `context` をプロパティに保存し、デリゲートコールバック側で使い回していた。書き換え可能な共有状態となり設計上の罠になるため廃止し、`handleSuccess`/`handleFailure` では `PersistenceController.shared.viewContext` を直接参照する。イニシャライザの `testContext` は、テストが本物の保存先に触れないためだけに使う
- **途中で切れた返事は、受け取った分を保存して印を付ける（FR-17・2026-12-27追加）**：`GeminiResponse.wasCutOff`（`finishReason` が `STOP` 以外）なら、`handleSuccess` が文章と一緒に `PartialTranscriptStore` へ印を付ける。Core Dataの形を変えないため、印は `UserDefaults`（`partialTranscripts`）に置く。最後まで届いたとき（オンデバイスの `TranscriptionService.saveResult` も含む）は印を消す。印は保存の前に付け、保存できてから消す。保存に失敗しても、欠けた文章が完成品に見えないようにするため。やり直しも途中で切れたら、今の文章が編集済みか、新しい文章より短くないときは、今の文章を残す
- **文字起こしの失敗は `Recording.failTranscription(_:in:)` で記録する（2026-12-27追加）**：文章がまだなければ `error`、すでにあれば `transcribed` に戻す。やり直しの失敗で `error` にすると、要約の失敗と見分けられず、要約タブに「要約できませんでした」と出るため。オンデバイスとクラウドの両方が使う
- **失敗時は `Recording.lastErrorDetail` に詳細を残す（コードレビュー🟡1対応）**：クラウド文字起こしはViewModelを経由しないため、失敗の詳細（HTTPステータスコード等）が画面に出せなかった。`updateStatus(_:detail:recordingId:context:)` で詳細を保存し、`RecordingDetailView` のエラーの案内に表示する

> **✅ スパイクテスト検証済み（2026-07-13）：** `mime_type: "audio/mp4"` でm4aファイルが正しく解析され、日本語文字起こしが返ることをcurlでの実地テストで確認済み。また `thinkingConfig.thinkingBudget: 0` を指定するとthinking無効化により消費トークンが約40%削減され（同一音声で364→219トークン）、精度への悪影響もないことも確認済み（当時のモデルは `gemini-2.5-flash`）。
>
> **2026-12-23の変更：** モデルを `gemini-3.5-flash-lite` に変え、指定を `thinkingLevel: "MINIMAL"` にした。新しいモデルと指定での実地テストは未実施。

---

### 2-6-1. AutoSummarizeService.swift（FR-18）

コード：`MPMM/Services/AutoSummarizeService.swift`

アプリ起動時・前面に戻ったとき・前面でクラウド文字起こし（FR-17）が終わったとき・詳細画面からのオンデバイス文字起こし（FR-04）が終わったときに呼ばれ、まだ要約されていない録音を1件ずつ要約する。RecordingRecoveryService（FR-15）とは目的が異なる（FR-15は状態を戻すだけ・本サービスは実際にFR-05を実行する）ため、別ファイルとして分離する。

- 前面にある間だけ始める。ロック中や他のアプリの使用中に始めると途中でプロセスが止まって失敗し得るうえ、ロック中はKeychainのAPIキーを読めない
- `CloudTranscriptionService.handleSuccess` も本サービスを呼ぶ。`SummarizationService` を直接呼ぶと、同じ録音の二重の要約と並列実行が起こり得る
- 実行中に再び呼ばれたら、2つ目は始めない。1件ごとに一覧を取り直すので、後から増えた録音も拾える
- APIキーを読めなかった録音は `transcribed` のまま残る。同じ回では繰り返さず、次に呼ばれたときに試す
- 途中までの文字起こし（`PartialTranscriptStore`）は選ばない。欠けた文章に、知らないうちに料金をかけないため

---

### 2-5. SummarizationService.swift

コード：`MPMM/Services/SummarizationService.swift`・`MPMM/Models/SummaryFormat.swift`

`SummarizationService` クラスは `@MainActor` である（Core Data操作は加えて `context.perform` でもスレッド安全性を確保している）。

#### 設計の要点

- **`@MainActor` にした理由（コードレビュー🔴2対応・2026-08-01）**：`beginBackgroundTask` の `expirationHandler` と `defer` の両方から同じ `bgTask` 変数を捕捉する必要があり、非MainActor関数内では Swift 6 の並行性チェックで「reference to captured var in concurrently-executing code」となりビルドが通らない。`TranscriptionService.swift` と同じ捕捉パターンに揃えるため、クラス全体を `@MainActor` にした
- **`expirationHandler` は必ず指定する（コードレビュー🔴2対応）**：以前は省略（nil）していた。Apple公式ドキュメントでは `beginBackgroundTask` は必ず `endBackgroundTask` と対にする必要があり、怠るとwatchdogによってアプリごと強制終了される（バックグラウンドタスク不具合の最大要因とされている）。猶予切れ時に自前で `endBackgroundTask` を呼ぶハンドラを渡す
- **形式は送る直前に `SummaryFormatStore().format(for: recordingId)` で読む**：要約を始める入口は3つ（録音停止直後・SCR-02・`AutoSummarizeService`）あるが、どれも `summarize(recordingId:)` を通るため、読み取りはここだけで済む
- **作り直しに失敗したら今の要約を残す**：Summaryがすでにあるときは `status` を `summarized` に戻し、`lastErrorDetail` に理由を残す。SCR-02は、要約の上に案内を出す（画面を離れている間の失敗も伝わる）
- **途中で切れた返事は `truncated` として失敗にする（FR-05 エラー⑥・2026-12-27追加）**：`callGemini` が `GeminiResponse.wasCutOff` を見て、文章を返さずに投げる。分割した要約では、`makeSummary` がそこで終わるため残りを送らない。使用量は、この確認より先に記録する
- **長い文章を分けて送る途中で録音が削除されたら、残りを送らない（FR-12）**：1回送る前と、まとめの1回の前に、録音があるかを確かめる
- **指示文は `SummaryFormat` に置く**：`prompt(for:)` と、分けた要約をまとめる `mergePrompt(_:)`（`Models/SummaryFormat.swift`）
- **HTTP 429 は `quotaExhausted` として区別する**：APIクレジット枯渇はユーザーの取るべき行動（残高確認）が他のHTTPエラーと異なるため、専用のエラーケースにして専用文言を出す（FR-05 エラー⑤）
- **失敗時は `Recording.lastErrorDetail` に詳細を残す（コードレビュー🟡1対応）**：`AutoSummarizeService`（FR-18）経由のバックグラウンド要約はViewModelを経由しないため、失敗の詳細が画面に出せなかった。`detailMessage(for:)` で `SummarizationError` を文言に変換し、`updateStatus(_:detail:...)` で保存する。成功時は `nil` にクリアする

---

## 3. ViewModel 定義

### 3-1. RecordingViewModel.swift（SCR-03 用）

コード：`MPMM/ViewModels/RecordingViewModel.swift`

録音画面の状態と、録音の開始・停止・破棄・名前付けを受け持つ。録音そのものは `AudioRecorderService.shared` に任せる。

- `stopRecording` は、方式選択シートを出すべきか（`autoTranscribe` の設定と、呼び出し元の指定）を返す。出さず、エラーもないときは、呼び出し元はすぐに画面を閉じてよい
- 0秒の録音は、行と音声ファイルを消してFR-02 エラー①を出す
- 波形（`waveformLevels`）は、右端が最新で左へ流れる。静かな部屋の雑音は0とみなし、声が入っているかを見分けられるようにする
- 停止直後の名前（FR-14）は、空なら変えず、いま録音したものだけを変える。最近付けた名前の候補からは、重なりと、名前を付けていない録音を除く
- ライブアクティビティと外部からの操作は8章

---

### 3-2. RecordingDetailViewModel.swift（SCR-02 用）

コード：`MPMM/ViewModels/RecordingDetailViewModel.swift`

詳細画面から始める文字起こしと要約の、進み具合とエラーを持つ。

- 再生の状態は `PlaybackViewModel` に分ける。再生位置が動くたびに、長い文章まで作り直さないため
- APIキーがないときは、エラーではなくアラート（`showAPIKeyAlert`）を出す
- オンデバイスの文字起こしの後は、全文を表示してから自動要約を続ける（FR-04 手順8）。クラウドの後は `CloudTranscriptionService` が続ける
- クラウドへの切り替え（`switchToCloud`）は、APIキーを確かめてからオンデバイスを止める。逆にすると、どちらの処理もない「文字起こし中」の録音が残る。止められなければ（もう終わっていれば）送信しない
- 議事録だけ（FR-23）は、送信の準備だけを待つ。失敗の理由は `lastErrorDetail` に入るので、`summaryError` は使わない
- 要約がすでにあるときは、作り直しに失敗しても `summaryError` を空に戻し、今の要約を見せ続ける。理由は `lastErrorDetail` から出す
- 文字起こしを始めるときは、前の `summaryError` も消す。残すと、やり直しの後も要約タブに失敗の表示が出続ける

---

#### 再生の状態（FR-06）

コード：`MPMM/ViewModels/RecordingDetailViewModel.swift`

`PlaybackViewModel`（同じファイル）が `AudioPlayerService` を持ち、再生中かどうかと再生位置を公開する。`PlaybackBar` と `TranscriptEditorView` だけが監視する。15秒の移動は、先頭より前と末尾より後ろには出ない。

### 3-3. TranscriptionEstimator.swift（NF-08・FR-16の推定表示用）

コード：`MPMM/Services/TranscriptionEstimator.swift`

オンデバイス処理時間の実測記録と、FR-16シートに表示する推定時間・推定費用の算出を担う。オンデバイスの時間は、直近の実測の平均から出す。記録がなければ `nil` を返し、シートに「未計測」と出す。クラウドの費用は、録音の長さと公開単価から出す（FR-16の算出式）。

### 3-3-1. ProcessingProgress.swift・ProcessingProgressTracker.swift（FR-22）

コード：`MPMM/Models/ProcessingProgress.swift`・`MPMM/Services/ProcessingProgressTracker.swift`

計算はModels側に、処理中の録音ごとの記録はTrackerに置く。処理の側は値を渡すだけで、進み具合の都合で文字起こしや要約の成否は変わらない。

- **オンデバイスは、WhisperKit（0.9.4）の `progress` を1秒ごとに読む**：前の文字起こしが途中で失敗すると、次の回の値が前の続きに足されて1を超える。始まりの値を引いて使う
- **区間の途中の位置は、`transcribe` の `callback` で受ける**：約30秒の区間を終えるたびにしか `progress` が動かず、短い録音では一気に20%以上飛ぶため。最後のトークンが時刻なら、区間の始まりに足す。前の区間の知らせが遅れて届くことがあるので、区間が変わった直後に秒数が増えていたら捨てる
- **速さは、区間を終えた値だけで測る**：区間の中は文字にする処理だけが続き、進み方にむらがあるため
- **2件同時のときは値を使わない**：2件が同じ `progress` に足されて見分けられないため、時間の目安に切り替える
- **裏に回った時刻と戻った時刻の両方で、速さの計算をやり直す**：止まっていた時間を数えると、残り時間が大きく伸びるため
- **クラウドの送信量は `didSendBodyData` で受け、起動時と前面に戻ったときに `refreshUploadProgress()` で読み直す**：裏にいる間の通知は届かないことがあるため。読み直す前に `reattachSession()` を呼ぶ。先にセッションだけを作ると、対応表がないまま結果が届き、捨てられるため
- **クラウドの分だけを保存する**：オンデバイスと要約は、アプリが終了すると処理も止まるため
- **画面は `TimelineView` で1秒ごとに読む**：返事を待つ間は、値の変化ではなく時間で進むため。一覧では、処理中の行だけで動かす

### 3-4. TranscriptionMethodSheet 用の状態（FR-16）

コード：`MPMM/Views/TranscriptionMethodSheetView.swift`

録音の停止直後（SCR-03）と詳細画面（SCR-02）が、同じシートを使う。シートは `durationSeconds` を受け取って時間と料金の目安を出し、選んだ方式と要約の形式を `onSelect` で返すだけにする。実行と、APIキーがないときの案内は、呼び出し元が行う。出すかどうかは、`RecordingViewModel.shouldShowMethodSheet` と `RecordingDetailViewModel.showMethodSheet` が持つ。

カードの文言は、画面とテストで同じものを使うため `TranscriptionMethodCard`（`TranscriptionMethodSheetView.swift`）にまとめる。自動要約がオンのときは、オンデバイスでも、文章の送信と料金を知らせる文を足す。

録音停止直後は、`name: Binding<String>` と `recentNames` を渡して名前の欄を出す（FR-14）。保存はシートの `onDismiss` で1回だけ行う。

`isFirstCloudUse` の判定は `UserDefaults.standard.bool(forKey: "hasUsedCloudTranscription")` で行い、確認に同意してクラウド方式を選んだときに `true` をセットする。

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

コード：`MPMM/App/MPMMApp.swift`・`MPMM/Core/Notifications.swift`

ウィジェット起動の通知には `@State` Bindingではなく `NotificationCenter` 経由のpub/sub方式（`.mpmmStartRecording`）を採用している。`ContentView` を経由せず `RecordingListView` が直接 `onReceive` で購読するため、Binding経由でのバケツリレーが不要になる（`Core/Notifications.swift` 参照）。
`init()` では `MPMMTheme.applyGlobalAppearance()`（グローバル外観）と `RecordingSyncService.shared.activateSession()`（Apple Watchからのファイル転送受信を有効化・FR-20・保留中）を呼び出す。
`init()` では `RecordingRecoveryService.recoverInterruptedRecordings(in:)`（FR-15）も呼び、録音中にアプリが終了した行を復旧する。`task { }` で呼ぶと、先に始まった新しい録音を中断と誤認するおそれがあるため、録音を受け付ける前の `init()` で同期的に実行する。その前に、`PendingRecordingDeletions().recover(in:)`（FR-12）で前回中断された削除を再開し、`RecordingFinalizer.removeLeftovers()` で変換の途中で残った音声の写しを消す。

`task { }` はWhisperKit初期化より前に、以下の順で復旧・取り込み処理を実行する。

1. `RecordingViewModel.endOrphanedLiveActivities()`（FR-19）で、前回の録音中に終了して残ったLive Activityを片付ける。続けて `CloudTranscriptionService.shared.activeRecordingIds()`（FR-17）
   中で `reattachSession()` を呼んでbackgroundセッションを再接続し、`pendingTasks` をUserDefaultsから復元する。OSが送信を続けている録音のIDを返す
2. `RecordingRecoveryService.recoverStuckStatuses(context:uploadingRecordingIds:)`（FR-15）
   中断されたまま残っている `transcribing`/`summarizing` ステータスを復旧する。手順1で得た、送信が続いている録音は中断とみなさない（未処理に戻すと、再実行で二重に課金される）。続けて、送信が残っていない録音の進み具合を消して送った量を読み直し（FR-22）、`CloudTranscriptionService.shared.cancelOrphanedUploads(context:)`（FR-12）で、録音が削除された送信を取り消す
3. `CloudTranscriptionService.cleanupOrphanedPendingUploads()`（コードレビュー🟡4対応）。続けて `SummaryFormatStore().removeDeletedRecordings(context:)` で、削除された録音の要約の形式の記憶を消す（FR-05）。`PartialTranscriptStore` も同じように消す（FR-17）
   `PendingUploads` 内で1時間以上残っている孤立した一時ファイルを削除する
4. `PendingImportService.importPendingFiles(context:)`（FR-21）
   共有シート経由でインポート待ちになっている音声ファイルを取り込む。続けて `RecordingFinalizer.finalizeAll(in:isRecording:)`（FR-15）で、中身がADTSのまま残った音声をm4aへ直す
5. `AutoSummarizeService.summarizePendingTranscriptions(context:)`（FR-18）
   クラウド方式（FR-17）完了後に連鎖実行されなかった要約を拾う。復旧（手順2）の直後に `AutoSummarizeService.didFinishLaunchRecovery` を `true` にし、それまでは要約を始めない
6. `transcriptionService.initialize()`（FR-00）
   WhisperKitモデルを使える状態にする。保存済みなら通信せず、オーバーレイも出さない（2-4節）

ウィジェットのタップは `onOpenURL` で受ける。`Info.plist` にURLスキームは登録しない。登録すると、ほかのアプリやWebページからも録音を始められるため（FR-11）。

起動後は、`UIApplication.didBecomeActiveNotification` を受けるたびに手順5と同じ処理を呼ぶ（FR-18）。

**FR-17（クラウド文字起こし）対応：** background URLSessionがアプリ終了後に転送を完了した場合、iOSは `UIApplicationDelegate` の `application(_:handleEventsForBackgroundURLSession:completionHandler:)` を呼び出してアプリを起動する。SwiftUIの `App` プロトコルは直接このコールバックを受け取れないため、`@UIApplicationDelegateAdaptor` で薄いAppDelegateを追加し、受け取った `completionHandler` を `CloudTranscriptionService.shared.backgroundCompletionHandler` に保存する。

> **重要な修正（実際の課金インシデントで判明・2026-08-21）：** アプリが完全終了した状態でこの経路から再起動される場合、SwiftUIの `.task { }`（4-2節冒頭・ルートViewに付与）が実行される保証がない（Viewが実際に描画されない起動のため）。`CloudTranscriptionService.shared.reattachSession()`（`pendingTasks` をUserDefaultsから復元する処理。2-6節参照）が `.task { }` からしか呼ばれていなかったため、この起動経路では `pendingTasks` が空のまま `urlSession(_:task:didCompleteWithError:)` が発火し、`guard let recordingId = pendingTasks[taskId] else { return }` でレスポンス（文字起こし結果・トークン使用量）が丸ごと破棄されていた。Gemini側は音声を最後まで処理済み（課金対象）のため、実機で自己集計トークン使用量（概算¥43相当）とGoogle公式請求額（実測¥998）に約23倍の差が生じるインシデントが発生した。対応として、このAppDelegateの中でも `reattachSession()` を呼び、SwiftUIのView描画に依存せず確実に復元するよう修正した。順番は、`backgroundCompletionHandler` を保存してから `reattachSession()` を呼ぶ。再接続でイベントの配信が再開する前に、ハンドラを登録しておくため。

---

### 4-2-1. RecordingDetailView.swift（本実装版 重要差分）

コード：`MPMM/Views/RecordingDetailView.swift`

- ① 要約は `swift-markdown-ui` の `Markdown` で表示する（FR-07）。保存済みの要約を開くだけで通信しないよう、本文の画像URLは読み込まない
- ② 再生の操作（`PlaybackBar`）とタブは画面の上に固定し、長い文章を読みながら使えるようにする（FR-06）
- ③ コピー・共有・編集は、画面の下に固定する（FR-09）
- ④ 編集は別の画面（`Views/TranscriptEditorView.swift`）で行う（FR-08）
- ⑤ 方式選択シートが閉じ終わる前はアラートを出せないため、APIキーがない案内は `onDismiss` まで待つ

#### ⑥ ViewModelを経由しない失敗のフォールバック表示（コードレビュー🔴3・🟡1対応）

FR-17（クラウド文字起こし）はbackground URLSessionのデリゲート内で完了し、FR-18（自動要約）は画面を通さずにサービスを呼ぶ。どちらも `RecordingDetailViewModel` を経由しないため、失敗しても `viewModel.transcriptionError` / `viewModel.summaryError` には何も入らない。文章や要約がまだないときは、Core Data上の `status` だけが `"error"` になる。

このままでは「まだ文字起こししていません」という誤った表示になってしまうため、両タブに `status == .error` を見るフォールバック分岐を置く。表示文言には `Recording.lastErrorDetail`（サービス側が保存した詳細。1-1節参照）を使い、未設定の場合のみ汎用文言にフォールバックする。

- **文字起こしタブ**：`status == .error` かつ文字起こしテキストが空のとき
  → 「文字起こしできませんでした」と、`recording.lastErrorDetail` をもとにした案内（`ErrorAdvice`。FR-07「エラーの案内」）
  → タップで方式選択シート（FR-16）を再表示する。0秒の録音は、再試行しても成功しないためボタンを出さない（FR-15 エラー①）

- **要約タブ**：`status == .error` かつ文字起こしテキストが存在し、要約が空のとき
  （文字起こしは成功しているので要約側の失敗と判断できる）
  → 「要約できませんでした」と、同じ形の案内
  → タップで要約を再実行する

#### ⑦ 途中までの文字起こしの案内（FR-17・FR-07）

`PartialTranscriptStore` の印がある録音では、文章の上に `partialNotice` を出す。要約の「作り直せませんでした」（`remakeNotice`）と同じ枠（`noticeCard`）を使う。

- 文章がある間は、やり直しに失敗してもエラーの画面に切り替えず、文章を見せ続ける。理由は `viewModel.transcriptionError`、なければ `status == .transcribed` のときの `lastErrorDetail` から出す
- やり直している間は、文字起こしの編集・コピーと、要約タブの「要約を作る」を出さない。編集はやり直しの結果で消え、要約は状態を取り合うため
- `remakeNotice` は `status == .summarized` のときだけ出す。`transcribed` の `lastErrorDetail` は、文字起こしのやり直しの失敗を表すため
- 文は `PartialTranscriptText.message(failure:hasSummary:)`（`Models/DisplayText.swift`）で組み立てる

---

### 4-3. RecordingListView.swift（本実装版 差分）

コード：`MPMM/Views/RecordingListView.swift`

- 一覧は `@FetchRequest` で読み、Core Dataの変更がそのまま映る
- 日付の見出し（`RecordingDates`）で分ける。並びは作成日時の新しい順なので、同じ見出しは必ず続く。開いたまま日をまたいでも「今日」「昨日」を正しく出すため、日付の変わり目と前面に戻ったときに基準の時刻を取り直す
- 録音ボタンは行に重ねず、下端に場所を取る。行を押すつもりで録音が始まるのを防ぐため。検索中は出さない
- 詳細への遷移は行の外に置く。名前の変更や日付の変わり目で行が動いても、開いている詳細を閉じないため
- 削除に成功したら、その録音の送信も取り消す（FR-12）

---

### 4-4. RecordingView.swift（本実装版 差分）

コード：`MPMM/Views/RecordingView.swift`

- マイクの許可がないときは、設定アプリを開くアラートを出す（FR-01 エラー①）
- 破棄は必ず確かめる。確認の間も録音は続ける。確認中に着信などで録音が終わったら、確認を閉じて結果のアラートを出す
- 停止した後は、方式選択シートを出すとき以外は一覧へ戻る。エラーのアラートを出すときは、閉じてから戻る。シートを閉じたときに、入力された名前を保存する（FR-14）
- 録音中のまま画面が閉じた場合は、シートを出さずに停止して保存する

---

### 4-5. SettingsView.swift（本実装版 差分）

コード：`MPMM/Views/SettingsView.swift`

- `autoTranscribe` と `autoSummarize` は `UserDefaults`、APIキーはKeychainから読む。2つの設定の初期値は `true`。`autoTranscribe` を切ると `autoSummarize` も切る
- 空のキーでは「保存」を押せない（NF-02）
- アプリが前面から外れたら、キーを伏せ字に戻す
- 利用料金は概算を表示し、残高は取得するAPIがないためAI Studioを開く。「集計をリセット」は確認してから行う（FR-10）

---

## 5. 型定義

### 5-1. Gemini API リクエスト / レスポンス型

コード：`MPMM/Services/SummarizationService.swift`

返事の型（`GeminiResponse`）は、要約とクラウド文字起こしの両方で使う。送る側の型（`GeminiRequest`）を使うのは要約だけで、文字起こしは音声を入れるため別に組み立てる。

- 出力の料金には思考トークンも含まれるが、`candidatesTokenCount` には入っていない。`billedOutputTokens` で足して数える（FR-10）
- 断られた返事には候補が、途中で止められた返事には文章がないことがある。その場合も使用量を読めるよう、どちらも省略できる形にする
- `wasCutOff` は、`STOP` 以外の理由が後から増えることがあるため、名前を並べずに「`STOP` ではない」で見分ける

---

### 5-1-1. UsageTracker.swift（FR-10・Gemini API利用料金の概算集計）

コード：`MPMM/Services/UsageTracker.swift`

Gemini APIは実際の請求額を取得するAPIを提供しないため、レスポンスの `usageMetadata` から自前でトークン数を積算し、公開単価から概算額を算出する（Google側の実際の請求額とは一致しない場合がある）。

要約（`SummarizationService.callGemini`）とクラウド文字起こし（`CloudTranscriptionService`）は、`usageMetadata` があれば `UsageTracker.shared.record(inputTokens:outputTokens:)` を呼ぶ。本文が空でも途中で切れても料金はかかるため、本文を確かめるより先に呼ぶ。累計は `UserDefaults` に残し、1円に満たないときは「1円未満」と表示する。

---

### 5-2. RecordingStatus.swift（本実装版・モックから継続使用）

コード：`MPMM/Models/RecordingStatus.swift`

録音の状態と、画面に出す名前・色を1か所で決める。Core Dataには文字列で保存するため、`rawValue` を変えると、保存済みの録音の状態を読めなくなる。

---

## 6. WidgetKit（MPMMWidget）

### 6-1. MPMMWidgetBundle.swift

コード：`MPMMWidget/MPMMWidgetBundle.swift`

ホーム画面・ロック画面のウィジェットと、ライブアクティビティ（8-4節）をまとめる。

---

### 6-2. MPMMWidget.swift

コード：`MPMMWidget/MPMMWidget.swift`

タップするとアプリを開いて録音を始める（`mpmm://startRecording`、FR-11）。

- 表示は変わらないので、項目は1件だけ返し、更新もしない
- 小さいホーム画面用は `Link`、ロック画面用は `widgetURL` を使う。ロック画面の丸型では `Link` が動作しないため
- 色は、アプリの `MPMMTheme` と同じ値を直接書く。ウィジェットのターゲットには `Theme.swift` を含めないため

> ⚠️ **Widget と Swift Concurrency 注意点**：Widget Extension は Main Target とは別プロセスで動作する。WhisperKit・Core Data・KeychainService は Widget Extension ターゲットには含めない。ホーム画面・ロック画面のウィジェットは静的表示のみで、録音・文字起こし・要約はアプリ本体が処理する。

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

コード：`MPMM/Services/AudioRecorderService.swift`

アプリでは `shared` だけを使い、App Intents（8-3節）からも同じインスタンスを参照できるようにする。一時停止状態を `@Published` で公開し、フォアグラウンド復帰時にSCR-03のUIへ即座に反映されるようにする。

`RecordingViewModel` は、`isPaused` と `isRecording` の変化を購読して画面に映す（8-6節）。

---

### 8-2. RecordingActivityAttributes.swift

コード：`MPMM/Activity/RecordingActivityAttributes.swift`

メインアプリ（`MPMM`）・Widget Extension（`MPMMWidget`）の**両ターゲット**にファイルを追加する（Xcodeのターゲットメンバーシップで両方にチェック）。`LiveActivityIntent` のperformを正しくアプリ本体プロセスで実行させるため、Attributes/ContentStateの型定義を両プロセスが持つ必要がある。

録音中は `effectiveStartDate`（一時停止の分だけずらした開始時刻）からOSが経過を数え、一時停止中は `pausedElapsedSeconds` の固定値を出す。

---

### 8-3. RecordingControlIntents.swift

コード：`MPMM/Activity/RecordingControlIntents.swift`

同じく **両ターゲット**に追加する。`LiveActivityIntent` に準拠することで、Live Activity上のボタンをタップした際の `perform()` がメインアプリのプロセス内で実行される（Widget Extensionプロセスでは `AudioRecorderService.shared` の実体である録音セッションに到達できないため必須）。

> **実装上の注意（実機ビルドで確認済み）：** このファイルはWidget Extensionターゲットにも型解決のためコンパイルされるが、`perform()` 内で参照する `AudioRecorderService`・`PersistenceController`・`RecordingViewModel` はメインアプリターゲットにしか存在しない。そのため本体ロジックは `#if APP_TARGET ... #endif` で括る。`APP_TARGET` はMPMMターゲットの `SWIFT_ACTIVE_COMPILATION_CONDITIONS`（Debug・Release両方）にのみ追加し、Widget Extensionターゲットには追加しない。`LiveActivityIntent` の `perform()` は実行時にアプリ本体プロセスの（＝`APP_TARGET` が有効な）コンパイル済みコードが使われるため、この分岐で実害なく両立できる。

- 一時停止したら、その時点の経過秒数を固定値として残す。再開したら、基準の時刻を「今 − その秒数」に直す
- 再開に失敗して状態が変わらなかったときは、表示を更新しない。止まっていた時間を経過時間に足さないため
- 停止では方式選択シートを出さず、`"idle"` で保存するだけにする。ロック画面ではシートを出せないため

> **補足：** `StopRecordingIntent` から呼び出す `RecordingViewModel.stopRecordingFromLiveActivity(recordingId:context:)` は、既存の `stopRecording(context:presentMethodChoice:)` のインスタンスメソッドとは別に、`AudioRecorderService.shared` の状態から直接停止処理を行うstaticメソッドとして実装する（Live Activity起動時点でSCR-03の `RecordingViewModel` インスタンスが必ずしも生存しているとは限らないため）。処理内容はFR-19の「処理フロー（停止・Live Activityのボタンからの操作）」を参照。

---

### 8-4. RecordingLiveActivityWidget.swift

コード：`MPMMWidget/RecordingLiveActivityWidget.swift`

ロック画面とDynamic Islandの表示を作る。`MPMMWidgetBundle` で、`MPMMWidget()` と並べて `body` に含める。

---

### 8-5. RecordingViewModel.swift（Live Activity統合・差分）

コード：`MPMM/ViewModels/RecordingViewModel.swift`

録音の開始に成功したら表示を始め、一時停止・再開で更新し、停止で消す。表示を始められなくても、録音は続ける（FR-19 エラー①）。録音中にアプリが終了すると表示だけが残って時間を進め続けるため、起動時に `endOrphanedLiveActivities()` で片付ける。

`currentActivity: Activity<RecordingActivityAttributes>?` を `RecordingViewModel` のプロパティとして保持する。

### 8-6. Live Activity操作とアプリ内状態の同期（重要・実機テストで判明した修正）

コード：`MPMM/Services/AudioRecorderService.swift`・`MPMM/ViewModels/RecordingViewModel.swift`

初期実装では `RecordingViewModel.pauseRecording()`/`resumeRecording()` が `AudioRecorderService.shared` の呼び出しとタイマー制御・Live Activity更新を自分自身で直接行っていた。この場合、**Live Activity側のボタンから一時停止/再開・停止した際にアプリ内（SCR-03）の状態が一切追従しない**（タイマーが止まらない・`isRecording`が`true`のまま等）というバグが実機テストで発見された。原因は、`AudioRecorderService.shared`（App Intent経由で操作される）と`RecordingViewModel`のローカルな`@Published`状態が完全に分離しており、外部からの変更を検知する仕組みがなかったこと。

**対応：** `AudioRecorderService`に`isRecording`も`@Published`公開し（既存の`isPaused`に加えて）、`RecordingViewModel`が`init()`で両方をCombine購読する。`pauseRecording()`/`resumeRecording()`は`AudioRecorderService.shared`の呼び出しのみを行うシンプルな薄いラッパーとし、アプリ内のタイマー制御・UI更新・Live Activity更新は購読側の`reconcilePausedState`/`reconcileRecordingStopped`に一本化する。これにより、操作がアプリ内ボタンから来てもLive Activityのボタンから来ても同じコードパスで一貫して反映される。

`reconcilePausedState` は、`recorderService.isRecording` も確かめる。停止処理は `isPaused`、`isRecording` の順に `false` にするため、これがないと停止を「再開」と取り違える。

Live Activityのボタンから操作したときは、Intent（8-3節）もLive Activityの表示を更新する。

### 8-7. Live Activityから停止した際、SCR-03を自動的に閉じる（実機テストで判明した修正）

コード：`MPMM/ViewModels/RecordingViewModel.swift`・`MPMM/Views/RecordingView.swift`

8-6の同期修正後、状態（`isRecording`/`isPaused`/タイマー）は正しく更新されるようになったが、**SCR-03（録音中画面）自体を閉じる処理がどこにも存在しない**ため、Live Activityの停止ボタンから停止した場合、SCR-03が「完了」状態の空白画面のまま開きっぱなしになり、ユーザーが自力で閉じる手段がなくなる不具合が実機テストで見つかった（`RecordingView.swift`の`dismiss()`呼び出しは、SCR-03自身の停止/キャンセルボタン・エラーアラート・方式選択シートのdismissハンドラからしか呼ばれておらず、外部トリガーの停止経路を想定していなかった）。

**対応：** `RecordingViewModel`に`shouldDismissAfterExternalStop: Bool`（`@Published`）を追加し、`reconcileRecordingStopped`が外部停止を検知した際に`true`にする。`RecordingView`はこれを`.onChange`で監視し、`dismiss()`を呼ぶ。

この`shouldDismissAfterExternalStop`は`reconcileRecordingStopped`の中でのみ`true`になる（アプリ内の停止ボタン経由の場合は`stopRecording(context:)`が先に`isRecording = false`を設定済みのため`reconcileRecordingStopped`のguardで弾かれ、発火しない）。そのためアプリ内操作による既存のdismiss/シート表示ロジックとは競合しない。

`.receive(on: DispatchQueue.main)` を挟むことで、`AudioRecorderService`側の同期的なプロパティ変更と、この購読ハンドラの実行タイミングを次のRunLoopに逃がし、自己トリガー時（アプリ内ボタン操作）のタイミング競合を避けている。

### 8-8. アプリ内とLive Activityの経過時間表示のズレ修正（実機テストで判明した修正）

コード：`MPMM/ViewModels/RecordingViewModel.swift`

初期実装では、アプリ内（`RecordingViewModel.elapsedSeconds`）は1秒ごとにインクリメントする独立したカウンタ、Live Activity側は`effectiveStartDate`からの連続計算（`Text(timerInterval:)`）と、それぞれ別の計測方式を使っていた。この結果、実機テストで両者の表示に最大1秒程度のズレが生じることが判明した（例：アプリ内が「00:00:10」、Live Activityが「00:00:11」）。

**対応：** `RecordingViewModel`に`recordingEffectiveStartDate`・`pausedElapsedSeconds`を保持し、アプリ内の経過時間表示・Live Activityの表示の両方がこの同じ基準値を参照するように統一した。アプリ内の1秒タイマーは「加算」ではなく、毎回`Date().timeIntervalSince(recordingEffectiveStartDate)`から再計算する方式に変更した。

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

コード：`Xcode/MPMM Watch App Watch App/Services/WatchAudioRecorderService.swift`

`MPMM Watch App`ターゲットにのみ追加する。iPhone側の`AudioRecorderService`とは別プロセス・別ファイルシステムのため独立したクラスとする。録音設定（AAC/44,100Hz/128kbps/モノラル）はFR-01と統一する。ただし入れ物の形式は異なり、iPhone側は途中で終了しても読めるADTS（8-10節）、Watch側はm4aのまま。

- 許可の確認には、watchOS 4からあるコールバック形式のAPIを `async` で包んで使う。実機のApple Watch（Series 3）はwatchOS 8.8.2までで、`AVAudioApplication.requestRecordPermission()`（watchOS 10以降）を使えないため
- 転送は `transferFile` に任せる。iPhoneとつながっていなくてもOSが待ち行列に入れ、再送する（FR-20 エラー③）

---

### 9-2. RecordingSyncService.swift（iPhone側・新規）

コード：`MPMM/Services/RecordingSyncService.swift`

Apple Watchからのファイル転送を受信し、Core DataにRecordingエンティティを作成する。`MPMM`（メイン）ターゲットにのみ追加する。

- 受け取ったファイルは、コールバックの中で同期的に移す。抜けると、OSが元のファイルを消すため
- 同じ音声がすでにあれば残し、DBへの登録だけを試し直す。前回、登録に失敗していた場合に備える

`MPMMApp.swift` の `init()` で `activateSession()` を呼び、受信を始める。

---

### 9-3. WatchRecordingViewModel.swift（Watch側・新規）

コード：`Xcode/MPMM Watch App Watch App/ViewModels/WatchRecordingViewModel.swift`

Watchの録音画面の状態を持つ。経過時間は、iPhone側（8-8節）と同じく、基準の時刻から毎回計算する。

---

### 9-4. WatchRecordingView.swift（Watch側・新規）

コード：`Xcode/MPMM Watch App Watch App/Views/WatchRecordingView.swift`

Watchの録音画面。録音・一時停止・停止と、転送中の表示を行う。

---

### 9-5. MPMM_Watch_AppApp.swift（Watch側・新規エントリーポイント）

コード：`Xcode/MPMM Watch App Watch App/MPMM_Watch_AppApp.swift`

Watchアプリの入口。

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

コード：`Xcode/MPMMShareExtension/Info.plist`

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
    <key>NSExtensionPrincipalClass</key>
    <string>$(PRODUCT_MODULE_NAME).ShareViewController</string>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.share-services</string>
</dict>
```

> `NSExtensionMainStoryboard`は使用しない（`NSExtensionPrincipalClass`で直接`UIViewController`サブクラスを指定するSwiftUIベースの構成のため、Xcodeのテンプレートが生成する`MainInterface.storyboard`は削除する）。

### 10-2. ShareViewController.swift（Share Extension・新規）

コード：`Xcode/MPMMShareExtension/ShareViewController.swift`

`NSExtensionItem`から音声ファイルの`NSItemProvider`を取得し、一時ファイルURLをロードした上で`ShareExtensionView`（SwiftUI）をホストする。

- 渡されたURLはコールバックが終わると無効になるため、その場で一時フォルダへコピーする
- 一時フォルダは共有のたびに分ける。同じ名前の音声を続けて共有しても、別の操作のコピーに触れないようにするため

> `PendingImportService.appGroupIdentifier`（10-4節）はメイン・Share Extension両ターゲットに追加する（App Group識別子の文字列を一箇所で管理するため）。

### 10-3. ShareExtensionView.swift（Share Extension・新規）

コード：`Xcode/MPMMShareExtension/ShareExtensionView.swift`

共有の確認画面。ファイル名と「追加」「キャンセル」を出す。音声として読めなければ「このファイルは追加できません」と出し、「追加」は出さない（FR-21 エラー②）。

### 10-4. PendingImportService.swift（iPhone側・新規）

コード：`MPMM/Services/PendingImportService.swift`

`RecordingRecoveryService.swift`（FR-15）と同じ「起動時に一度だけスキャンして復旧する」パターンに従う。

- `appGroupIdentifier` を共有拡張と一緒に使うため、このファイルは両方のターゲットに入る。アプリにしかない型を使う部分は `#if APP_TARGET` で囲む
- 共有側は、コピーし終えた音声だけを、同じボリュームの中の移動で一度に見えるようにする。書きかけの音声を取り込まないため、別のボリュームへのコピーには切り替えない
- 音声を移した後、DBに登録する前に終了しても、目印（`.importing`）から次回起動時に再開する
- 音声データがないもの、0秒のもの、読めないと確定したものは消す（FR-21 エラー①）。一時的な失敗は残し、次回起動時に試す
- 中身がWAV・AIFFでも拡張子は `.m4a` になり、`AVURLAsset` では開けない。中身で判定する `AVAudioFile` で確かめ直し、使える音声を捨てない

`MPMMApp.swift` の `task { }` から、復旧と掃除の後に呼ぶ（4-2節の手順4）。

### 10-5. App Group有効化（Xcode設定）

`MPMM`・`MPMMShareExtension`の両ターゲットで、Signing & Capabilities → 「+ Capability」→ 「App Groups」を追加し、`group.com.hoshikenta.MPMM`にチェックを入れる（新規グループとして作成する）。
