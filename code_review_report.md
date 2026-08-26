# コードレビューレポート

**レビュー対象：** 今回セッションの変更ファイル（`CloudTranscriptionService.swift`／`SummarizationService.swift`／`AutoSummarizeService.swift`／`RecordingDetailViewModel.swift`／`RecordingViewModel.swift`／`AudioRecorderService.swift`／`MPMMApp.swift`）を中心に、関連する既存ファイル（`RecordingDetailView.swift`／`KeychainService.swift`／`PersistenceController.swift`／`Recording+Extensions.swift`／`RecordingRecoveryService.swift`／`TranscriptionService.swift`／`UsageTracker.swift`）を含めて確認
**レビュー日時：** 2026-08-01
**参照設計書：** MPMM_requirements.md（FR-04・FR-05・FR-16・FR-17・FR-18・NF-02・NF-04・NF-06）／MPMM_architecture.md／MPMM_detailed_design.md（2-5・2-6・2-6-1・3-2・4-2節）
**方針：** 🔴（必須修正）はその場で自動修正済み。修正後、Xcodeプロジェクト全体（アプリ本体＋Widget Extension＋Testsターゲット）のビルドを実施し、エラー・警告ゼロを確認済み。

---

## サマリー

| 深刻度 | 件数 |
|---|---|
| 🔴 必須修正（修正済み） | 4件 |
| 🟡 修正推奨 | 5件 |
| 🟢 任意改善 | 3件 |

---

## 🔴 必須修正（自動修正済み）

### 1. background URLSession転送がアプリ完全終了後に完了すると、結果が握りつぶされる

**ファイル：** `MPMM/Services/CloudTranscriptionService.swift`
**カテゴリ：** 設計書との整合性（NF-06）／アーキテクチャ（ライフサイクル管理）

**問題：**
`pendingTasks`（`taskIdentifier → recordingId` の対応表）はクラスのプロパティとしてメモリ上にのみ存在し、どこにも永続化されていなかった。NF-06は「クラウド方式はbackground URLSessionによりアプリプロセスの生死に関わらずiOSのシステムデーモンが転送を継続し、完了時にアプリが終了していればiOSがバックグラウンドで起動して後続処理を完了させる」と明記しているが、実際にアプリが完全終了した状態から `handleEventsForBackgroundURLSession` 経由で再起動されると、`CloudTranscriptionService` は新しいプロセスでシングルトンが再生成されるため `pendingTasks` は空になる。この状態で転送完了のデリゲート（`urlSession(_:task:didCompleteWithError:)`）が呼ばれても
```swift
guard let recordingId = pendingTasks[taskId] else { return }
```
で即座にreturnし、Gemini APIから返ってきた文字起こし結果もエラー通知も一切処理されない。ユーザーは録音が"transcribing"のまま取り残され（次回起動時にRecordingRecoveryServiceが"idle"に戻すだけ）、実際には完了していたはずの文字起こし結果とAPI利用料金だけが無駄になる。まさにこの仕組み（AppDelegate + reattachSession）が対応するはずのシナリオが機能していなかった。

**修正内容：**
`taskIdentifier → recordingId` のマッピングをUserDefaultsにも永続化し、`reattachSession()`（アプリ起動時に`MPMMApp.swift`から呼ばれる）でセッション再接続前に読み戻すようにした。

```swift
// 修正後（抜粋）
func reattachSession() {
    restorePendingTasks()
    _ = session
}

private func restorePendingTasks() {
    guard let saved = UserDefaults.standard.dictionary(forKey: Self.pendingTasksDefaultsKey) as? [String: String] else { return }
    for (taskIdKey, recordingIdString) in saved {
        guard let taskId = Int(taskIdKey), let recordingId = UUID(uuidString: recordingIdString) else { continue }
        pendingTasks[taskId] = recordingId
    }
}

private func persistPendingTasks() {
    let dict = Dictionary(uniqueKeysWithValues: pendingTasks.map { (String($0.key), $0.value.uuidString) })
    UserDefaults.standard.set(dict, forKey: Self.pendingTasksDefaultsKey)
}
```
`transcribe()` でタスク開始時、および `didCompleteWithError` の `defer` ブロック（クリーンアップ時）の両方で `persistPendingTasks()` を呼び、常に最新状態を保存するようにした。

---

### 2. `SummarizationService` の `beginBackgroundTask` に `expirationHandler` がなく、Apple公式ガイダンスに反していた

**ファイル：** `MPMM/Services/SummarizationService.swift`
**カテゴリ：** コード品質／アーキテクチャ（beginBackgroundTaskのライフサイクル管理）

**問題：**
```swift
// 修正前
let bgTask: UIBackgroundTaskIdentifier = await MainActor.run {
    UIApplication.shared.beginBackgroundTask(withName: "MPMM.summarization")
}
```
コード内のコメントは「expirationHandlerは省略：OS側が猶予切れ時に強制終了するだけで十分」としていたが、Apple公式ドキュメントを確認したところ、`beginBackgroundTask` は「呼んだら必ず `endBackgroundTask` で対にする」ことが要求されており、`expirationHandler` を指定しないと猶予切れ時に自前で `endBackgroundTask` を呼ぶ機会がなく、watchdogによる強制終了につながる（Appleの説明では「バックグラウンドタスク不具合の第一の原因」）。同じファイル群にある `TranscriptionService.swift` は既に正しく `expirationHandler` を実装しており、今回追加された `SummarizationService.swift` だけが一貫性のない実装になっていた。

**修正内容：**
`TranscriptionService.swift` と同じパターンに揃え、`expirationHandler` 内で `endBackgroundTask` を呼ぶようにした。

```swift
// 修正後
var bgTask = UIBackgroundTaskIdentifier.invalid
bgTask = UIApplication.shared.beginBackgroundTask(withName: "MPMM.summarization") {
    UIApplication.shared.endBackgroundTask(bgTask)
}
defer {
    UIApplication.shared.endBackgroundTask(bgTask)
}
```
この修正のためには `SummarizationService` を `@MainActor` にする必要があった（非`@MainActor`のままだと `var bgTask` を `expirationHandler` と `defer` の両方から捕捉する形になり、Swift 6の並行性チェックで「reference to captured var in concurrently-executing code」というビルドエラーになることを実機ビルドで確認した）。`TranscriptionService`・`CloudTranscriptionService` は既に `@MainActor` であり、今回の変更で3つのサービスの並行性モデルが揃った。

**参考（WebSearchでApple公式見解を確認）：**
> You must end every background task that you begin. Failure to do so will result in your app being killed by the watchdog... Failing to end a background task is the number one cause of background task problems on iOS.
[beginBackgroundTask(withName:expirationHandler:) | Apple Developer Documentation](https://developer.apple.com/documentation/UIKit/UIApplication/beginBackgroundTask(withName:expirationHandler:))

---

### 3. クラウド文字起こし・バックグラウンド要約の失敗が詳細画面にバナー表示されない

**ファイル：** `MPMM/Views/RecordingDetailView.swift`
**カテゴリ：** 設計書との整合性（FR-17表示（異常系）／FR-05表示（異常系））／エラーハンドリングの網羅性

**問題：**
`CloudTranscriptionService` の失敗処理（`handleFailure`）と、`AutoSummarizeService`／`CloudTranscriptionService.handleSuccess` 経由で呼ばれる `SummarizationService` の失敗は、いずれも `RecordingDetailViewModel` の `do-catch` を経由せず、Core Dataの `status` を直接 `"error"` に更新するだけで完結する（`try?` で例外を握りつぶしている）。そのため `RecordingDetailViewModel.transcriptionError` / `summaryError` は `nil` のままとなり、`RecordingDetailView` は
```swift
} else if let text = transcription?.text, !text.isEmpty {
    ...
} else {
    emptyTabView(message: "文字起こしが未実行です。", ...)  // ← ここに落ちる
}
```
という分岐で「文字起こしが未実行です」という**誤った**メッセージと「開始」ボタンを表示していた。要求仕様（FR-17エラー①②④、FR-05エラー②③⑤）はいずれも「SCR-02の上部に赤いバナー」＋「再試行」ボタンの表示を明記しており、これを満たしていなかった。この経路（デリゲートコールバック・アプリ起動時の遅延実行）で発生する失敗は、ネットワークエラーやHTTPエラーなど実運用で最も発生しやすいパターンであるため、影響は大きいと判断した。

**修正内容：**
`viewModel.transcriptionError` / `summaryError` が `nil` でも、Core Data上の `status == "error"` から失敗を検知してバナーを出すフォールバック分岐を追加した。

```swift
// transcriptionTabContent（抜粋・追加分）
} else if recording.statusEnum == .error, transcription?.text?.isEmpty != false {
    errorBanner(message: "文字起こしに失敗しました。もう一度試してください。") {
        viewModel.presentMethodSheet()
    }
}
```
```swift
// summaryTabContent（抜粋・追加分。文字起こしテキストが存在するのにstatusが"error"の場合のみ
// ＝要約側の失敗と判断。文字起こし自体が失敗している場合は既存の「先に文字起こしを実行してください」に委ねる）
} else if recording.statusEnum == .error, let transcribedText = transcription?.text, !transcribedText.isEmpty,
          summary?.text?.isEmpty != false {
    errorBanner(message: "要約に失敗しました。もう一度試してください。") {
        if let id = recording.id {
            Task { await viewModel.startSummarization(recordingId: id, context: viewContext) }
        }
    }
}
```
**残課題（🟡として下記に記載）：** このフォールバックは「エラーが起きた」ことは正しく検知できるが、Core Data側にはHTTPステータスコードなど詳細が残らないため、FR-05エラー②が要求する「エラーコード: {コード}」の表示までは再現できない。詳細は🟡セクション参照。

---

### 4. クラウド文字起こしのアップロード用一時ファイルがiCloud/iTunesバックアップから除外されていなかった

**ファイル：** `MPMM/Services/CloudTranscriptionService.swift`
**カテゴリ：** セキュリティ（NF-02：音声データの機密情報の扱い）

**問題：**
NF-02は「音声ファイルはDocumentsディレクトリに保存し、`isExcludedFromBackup = true` でiCloudバックアップ対象外にする」と定め、`AudioRecorderService.swift` はこれを正しく実装している。しかし今回新設された `PendingUploads`（`Application Support`配下）ディレクトリは、ユーザーの録音音声をbase64エンコードしてまるごと含んだJSONリクエストボディの一時ファイルを保存する場所であるにもかかわらず、`isExcludedFromBackup` が設定されていなかった。`Application Support` はデフォルトでiCloud/iTunesバックアップの対象になるため、転送中にバックアップのタイミングが重なると、本来バックアップ対象外にしているはずの音声データの複製がバックアップに含まれてしまう可能性があった。

**修正内容：**
`AudioRecorderService.swift` と同じ手法で、ディレクトリ生成時に `isExcludedFromBackup = true` を設定した。

```swift
private static func pendingUploadsDirectory() -> URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        .appendingPathComponent("PendingUploads", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var dirURL = dir
    var resourceValues = URLResourceValues()
    resourceValues.isExcludedFromBackup = true
    try? dirURL.setResourceValues(resourceValues)
    return dir
}
```

---

## 🟡 修正推奨（ユーザーが判断）

### 1. バックグラウンド経路のエラーで具体的なHTTPステータスコードが表示できない

**ファイル：** `MPMM/Views/RecordingDetailView.swift`／`MPMM/Services/CloudTranscriptionService.swift`
**問題：** 🔴-3で追加したフォールバックはCore Dataの `status` のみから復元するため、汎用メッセージしか出せない。FR-05エラー②（「要約に失敗しました（エラーコード: {code}）」）やFR-17エラー②を厳密に満たすには、失敗時のHTTPステータスコード等を（例えばRecordingエンティティに `lastErrorDetail` のようなフィールドを追加するか、UserDefaultsに直近のエラー情報を記録するなど）どこかに永続化してView側から参照できるようにする必要がある。
**修正しない場合のリスク：** ユーザーは「失敗した」ことと再試行ボタンは得られるが、エラーの原因（クレジット切れなのか、一時的なネットワーク障害なのか等）を画面上で判別できない。デバッグログには出力されているため、開発者側の調査には支障はない。

### 2. `CloudTranscriptionService.context` がシングルトンの可変プロパティになっている

**ファイル：** `MPMM/Services/CloudTranscriptionService.swift`
**問題：** `transcribe()` 呼び出しのたびに `self.context = context` で上書きされる設計。現状はアプリ全体で単一の `persistenceController.viewContext` しか使っていないため実害はないが、将来的に複数コンテキストを扱うようになった場合、同時に走る複数のクラウド文字起こしが互いの `context` を上書きし合う設計になっている。
**修正しない場合のリスク：** 現状は無害。将来の拡張時に見落としやすい潜在的な設計上の罠。

### 3. `CloudTranscriptionError.httpError` / `.parseFailed` が実質到達不能なコード

**ファイル：** `MPMM/Services/CloudTranscriptionService.swift`／`MPMM/ViewModels/RecordingDetailViewModel.swift`
**問題：** これらのケースは列挙型として定義され、`RecordingDetailViewModel` にも対応するcatch節があるが、実際には `transcribe()` からthrowされることがなく（非同期のURLSessionDelegate内でCore Data更新のみ行い、呼び出し元には返らない）、常に到達しないデッドコードになっている。
**修正しない場合のリスク：** 動作に影響はないが、将来のメンテナンス時に「ここでハンドリングされているはず」という誤解を招く。

### 4. PendingUploads内の孤立ファイル・UserDefaultsエントリのクリーンアップ機構がない

**ファイル：** `MPMM/Services/CloudTranscriptionService.swift`
**問題：** タスク完了イベントが何らかの理由で二度と届かなかった場合（極端なエッジケース）、`PendingUploads` 内の一時ファイルと🔴-1で追加した永続化エントリが残り続ける可能性がある。
**修正しない場合のリスク：** 通常運用ではほぼ発生しないが、長期間・大量に発生すると数KB〜数十KB程度のディスク使用量が微増する。アプリ起動時に一定期間より古いファイル・エントリを掃除する処理を追加すると堅牢性が上がる。

### 5. `RecordingDetailViewModel.startTranscription` のエラーメッセージがFR-17の要求と一部異なる

**ファイル：** `MPMM/ViewModels/RecordingDetailViewModel.swift`
**問題：** 上記🟡-1と関連するが、`TranscriptionDetailError` に `httpError(Int)` ケースがなく、`SummaryDetailError.httpError(Int)` と非対称になっている。ライブなViewModel経由の失敗（起動直後にクラウド文字起こしを開始し、アプリを閉じずに待っている間に同期的にエラーへ倒れるケースなど）でも、現状はステータスコードを画面に出せない。
**修正しない場合のリスク：** 🟡-1と同様。

---

## 🟢 任意改善

- `MPMM/Services/CloudTranscriptionService.swift`：リクエストボディを `[String: Any]` + `JSONSerialization` で組み立てており、`SummarizationService.swift` の `GeminiRequest`（Encodable）と一貫性がない。`inline_data`・`generationConfig` を含む専用のEncodable型を定義すると型安全性が上がる。
- `MPMM/Services/CloudTranscriptionService.swift`／`MPMM/Services/SummarizationService.swift`：Gemini APIのエンドポイントURLがそれぞれのファイルに個別にハードコードされている。共通の定数・設定に切り出すと変更時の修正漏れを防げる。
- `MPMM_requirements.md` FR-17の「処理フロー」節：ステップ3（status→"transcribing"）がステップ4（APIキー確認）より先に書かれているが、直後の「表示（異常系）」節ではFR-17エラー③（APIキー未設定）について「statusは変更しない」としており、両者が矛盾している。実装（今回確認した限り）はエラー定義側の意図（未変更）を正しく満たしていたため実害はないが、ドキュメントの記述順を整理すると誤解を防げる（コード修正ではなくドキュメント修正が望ましいため、次回設計書更新時にご確認ください）。

---

## Core Dataスレッド安全性・機密情報の扱いに関する追加確認（問題なし）

ユーザー指示に基づき、以下を重点的に確認したが問題は見つからなかった。

- **Core Dataアクセス：** `NSFetchRequest` を発行している全箇所（`CloudTranscriptionService`／`SummarizationService`／`AutoSummarizeService`／`RecordingRecoveryService`／`TranscriptionService`／`Recording+Extensions.swift`のヘルパー）を確認し、すべて `context.perform { }` の中から呼ばれていることを確認した。Viewからの直接アクセス（`recording.title` 等）はSwiftUIの `@FetchRequest` 経由か、`viewContext`（メインキュー確定コンテキスト）に対する `@MainActor` コンテキストからの読み取りのみで、いずれもApple推奨の範囲内。
- **APIキーの扱い：** `KeychainService` 経由のみで読み書きされており、`UserDefaults` への保存やログ出力は確認されなかった（NF-02準拠）。
- **`[weak self]` の使用：** `RecordingViewModel` のTimerクロージャ（`[weak self] _ in guard let self else { return }; Task { @MainActor in ... } }`）は、Timer→クロージャ→ViewModelの保持サイクルを正しく断ち切りつつ、`@MainActor` プロパティへは`Task`で再度ホップする妥当な実装だった。他の `[weak self]` 使用箇所（`AudioPlayerService`／`RecordingDetailViewModel`のCombine `sink`）も同様に適切。

---

## ビルド確認

修正後、以下をすべて実行しビルド成功・警告ゼロを確認した。

```
xcodebuild -project Xcode/MPMM.xcodeproj -scheme MPMM -destination 'generic/platform=iOS Simulator' -configuration Debug build
→ BUILD SUCCEEDED（プロジェクトファイルの警告・エラー 0件）

xcodebuild -project Xcode/MPMM.xcodeproj -scheme MPMM -destination 'generic/platform=iOS Simulator' build-for-testing
→ TEST BUILD SUCCEEDED（MPMMTests・MPMMWidgetExtensionを含む）
```

なお🔴-2の修正で `SummarizationService` を `@MainActor` にした副作用として、`callGemini` 内の `UsageTracker.shared.record(...)` 呼び出しにあった不要な `await` が「no 'async' operations occur within 'await' expression」という警告を出したため、あわせて削除した（`UsageTracker` 自体も `@MainActor` のため、同一アクター内呼び出しに `await` は不要）。

---

## 総合評価

**🚨 必須修正ありのため対応済み → 修正後は ✅ 問題なし**

background URLSessionまわりの実装は、tmpディレクトリ問題・force quit時の転送キャンセル・自動要約の連鎖判定など、これまでの実機テストで発見された既知の問題には丁寧に対応済みだった。一方で、今回新たに発見した「プロセス完全終了後の再起動時にpendingTasksが失われる」問題は、まさにこの仕組みが対応するはずのシナリオ（アプリ終了中の転送継続）そのものが機能しない、根の深い不具合だった。`beginBackgroundTask`のexpirationHandler省略も、Apple公式ガイダンスに反する実装で、放置すると将来的にwatchdogによる強制終了の原因になり得た。いずれも今回のビルド確認で副作用がないことを確認済み。

実機での動作確認（progress.mdに記載の「次のアクション」：長時間録音での完走・完全終了後の再起動での要約追いつき・画面ロック中の継続）は、今回の修正内容を踏まえて改めて実施することを推奨する。特に🔴-1の修正は、これまで実機テストで再現できていなかった可能性が高い経路（完全終了後の背景起動によるレスポンス受信）に関わるため、可能であれば「文字起こし中にApp SwitcherではなくHome画面に戻ってしばらく放置し、OSにより自然にサスペンド/終了させてから結果を確認する」という手順での検証を勧める。
