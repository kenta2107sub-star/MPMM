---
paths:
  - "MPMM/**"
  - "MPMMWidget/**"
  - "Xcode/**"
---

# Swift を変えるとき

## 書き方の制限

- **Xcode 15.2（Swift 5.9、iOS 17.2 SDK）と Xcode 16.4 の両方で通る形にする。** iPhone に入れる版は本人の Mac の 15.2 で作り、GitHub Actions は 16.4 を使う。GitHub の成功だけでは、15.2 で通るとは言えない
- 画面は `Views/`、状態と操作は `ViewModels/`、OS や外部との連携は `Services/`、画面によらない計算と文言は `Models/` に置く。色と共通の部品は `Theme/` のものを使う
- 状態を持つ ViewModel と Service は `@MainActor` にする。callback からの更新も MainActor へ戻す
- コメントには対応する `FR-` の番号と、コードから分からない理由だけを書く
- `MPMM/Activity/` はウィジェット、`PendingImportService.swift` は共有拡張にも入っている。アプリにしかない型を参照する箇所は `#if APP_TARGET` で囲む
- `Xcode/MPMM/` のうち、`MPMMApp.swift` と `ContentView.swift` だけはビルドに使われていない。直すのは `MPMM/App/` の同じ名前のもの
- `Info.plist` に URL スキーム（`CFBundleURLTypes`）を登録しない。登録すると、ほかのアプリや Web ページから録音を始められる。ウィジェットのタップは、登録がなくても届く

## ファイルを足すとき

`Xcode/MPMM.xcodeproj/project.pbxproj` に手で登録する。新しく付ける ID は、先に `grep` して、ファイルの中に無いことを確かめる。
ID が別のファイルと重なると、ビルドは通るのに片方のテストが1件も動かず、「TEST SUCCEEDED」と出る。

## テスト

- 保存先は `PersistenceController(inMemory: true)`、設定は `UserDefaults(suiteName:)`、通信は `URLProtocol` の偽物に差し替える。本物のマイク、Gemini、WhisperKit のモデルは使わない
- 不具合の修正では、直す前のコードで、想定した理由で失敗することを見る。GitHub で見るときは、結果が出てから次を push する。同じ枝へ続けて push すると、先の実行が打ち切られる
- テストを足したら、実行した件数が、前回の件数に足した分を加えた数と合うかを見る

## 確認の順番

1. Mac なら `bash Tools/check/typecheck.sh` を裏で動かす（最初の1回は10分ほど、その後は1〜2分）。15.2 で通るかはここで分かる
2. `claude/` の枝へ push し、`bash Tools/check/ci-wait.sh` を裏で動かす（10〜20分）。全テストと Release ビルドの両方を見る
3. 画面を変えたら、普通の文字と大きい文字の画像で、文字の欠けと画面の外に出たボタンがないかを見る。データは作り物を使う。撮る仕組みは残していない。前回は、使い捨ての `claude/` の枝に、画面を画像に書き出すテストを足し、GitHub Actions の成果物で受け取った。クラウドからは成果物を受け取れない見込みなので、本人に見てもらう
4. 実機でしか分からないものを、本人に頼む
