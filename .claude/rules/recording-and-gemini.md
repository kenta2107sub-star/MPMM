---
paths:
  - "MPMM/Services/**"
  - "MPMM/ViewModels/**"
  - "MPMM/Models/**"
  - "MPMM/Core/**"
  - "MPMM/App/**"
  - "MPMM/Activity/**"
  - "MPMM/Tests/**"
  - "Xcode/MPMM.xcdatamodeld/**"
---

# 録音・文字起こし・要約の落とし穴

直した不具合と、調べて分かった制約。変えるときは、テストが守っている動きを残す。

## 録音

- **録音中の中身は ADTS、名前は `.m4a`。** m4a は閉じるまで1秒も読めず、異常終了で全部失う。止めた後と起動時に `RecordingFinalizer` が m4a へ直す
- ADTS のままでは、`AVAudioPlayer` と `AVURLAsset` が長さを大きく誤る。直す前のファイルは `AVAudioFile` で測る
- `AVURLAsset` は、拡張子と中身の形式が違うと開けない。形式は名前ではなく中身で見分ける（`CloudTranscriptionService.mimeType(of:)`）
- **長さを読めなかったことを0秒と扱わない。** 0秒の録音は自動で消されるので、録れている音声まで失う
- 着信などで中断した録音は、そこまでを保存して終える。同じファイルへ `record()` し直すと、前半を失うおそれがある
- 状態の復旧は `MPMMApp.init()` で、新しい録音を受け付ける前に行う。後にすると、いま録音中のものを中断と誤認する

## 保存

- **ファイルの場所を絶対パスのまま使わない。** アプリの更新で書類フォルダの場所が変わる。録音は `Recording.audioFilePath` を通し、ほかは相対パスで覚える
- **Core Data の形（`MPMM.xcdatamodeld`）は、相談してから変える。** 移し替えに失敗すると、アプリが開かず録音を読めなくなる。録音ごとの小さな設定は、`SummaryFormatStore` のように `UserDefaults` に置いている
- `await` の後は、録音が消されているかもしれない。結果を書く前に取り直し、無ければ何も保存しない。消した音声や行を復活させない

## Gemini（送るたびに料金がかかる）

- **OS に預けた送信は、アプリが終了しても続く。** 起動時に `activeRecordingIds()` を見ずに「中断」とみなすと、再実行で二重に課金される
- 録音を消したら、まだ送り終えていない送信を取り消す。送り終えたものは、使用量を記録するため止めない
- 上限の100MBは、base64 にした後のリクエスト全体にかかる。音声は74MBまでで、超えたら軽くしたコピーを送る
- 出力の料金には、思考トークン（`thoughtsTokenCount`）も含まれる
- **自動要約は、アプリが前面にある間だけ始める。** ロック中は Keychain の API キーを読めない
- 要約の開始は、必ず `SummarizationService.summarize(recordingId:context:)` を通す。録音ごとの形式はここで読まれる
- 作り直しに失敗したら、今の要約と「要約済み」を残し、理由を `lastErrorDetail` に入れる
- 「標準」の指示文は、1文字の変更でもテストが落ちるようにしてある。変えるのは、本人が要約の変更を望んだときだけ
- `finishReason` が `STOP` 以外の応答は、途中で切れている（`GeminiResponse.wasCutOff`）。要約は保存せずに失敗にし、文字起こしは受け取った分を保存して `PartialTranscriptStore` に印を付ける。印のある録音は自動で要約しない。印は保存の前に付け、保存できてから消す
- 文字起こしの失敗は `Recording.failTranscription` で記録する。文章があるのに `error` にすると、要約タブに「要約できませんでした」と出る
- 空の応答を「文字起こし済み」「要約済み」として保存しない
- 残高を取得する API は公開されていない（2026-12-25 に確認）。料金とモデル名は変わるので、触るときは公式の料金表を見る

## WhisperKit（0.9.4）

- `WhisperKit(model:)` は、モデルが保存済みでも通信し、圏外では失敗する。保存済みなら `modelFolder:` と `load: false` で開く。`load: false` が無いと、起動時に約1GBを読み込む
- モデルの準備は1つの `Task` を共有する。別々に始めると、約950MBを二重に読み込む

## 録音の状態を受け取る側

`@Published` を `receive(on: DispatchQueue.main)` で受けると、最初の値が遅れて届く。届いた値だけで「外から止められた」と判断せず、今の状態も確かめる。
