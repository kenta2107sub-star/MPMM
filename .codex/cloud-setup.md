# MPMM Codex Cloudセットアップ

## 1. 状態

`手順作成済み / GitHub未接続 / environment未作成 / Cloud未検証`

この文書はリポジトリ内の説明書であり、
Codex Cloud environmentへ自動適用される設定ファイルではない。

## 2. 対象

| 項目 | 値 |
|---|---|
| リポジトリ | `kenta2107sub-star/MPMM` |
| URL | `https://github.com/kenta2107sub-star/MPMM` |
| 既定ブランチ | `main` |
| 前提コミット | Codex運用文書を含むローカルコミット（Push後にハッシュを確定） |

Codex CloudはGitHub上のブランチまたはコミットをcheckoutする。
ローカルコミットをPushするまでは、Cloud検証を開始しない。

## 3. ランタイムと制約

推奨UI選択値：`Swift 5.10`、`Python 3.12`

根拠：

- `README.md`はSwift 5.9以上を要件としている
- XcodeプロジェクトはSwift Package Managerを使用している
- `Package.resolved`で依存リビジョンを固定している
- Codexの`universal`イメージで選択可能なSwiftのうち、要件を満たす最小値が5.10
- Codex運用設定のTOML検証に標準ライブラリ`tomllib`を使うため、Python 3.12を固定する

重要な制約：Codex CloudはLinuxコンテナで動作する。
Swiftツールチェーンは使えるが、Xcode、iOS SDK、Simulator、
署名環境、Apple実機は利用できない。

したがってCloudで実行できるのは、Swiftファイル単位の構文解析、
文書・Codex設定・Git差分の確認まで。
MPMMのビルド、XCTest、録音、バックグラウンド処理、
WhisperKit、Widget、Share Extension、Watch連携の動作確認は、
対応するmacOS・Xcode・iPhone実機で行う。

## 4. Setup方式

`Manual（静的確認専用）`

Automatic setupの対象package managerにSwift Package Managerは含まれない。
また、MPMMには`Package.swift`がなく、Xcodeプロジェクトが依存を管理する。
Linux上でXcode依存を解決しようとせず、固定ファイルとSwiftランタイムだけを確認する。

Environment settingsのsetup scriptへ、次をそのまま貼り付ける。

```bash
set -euo pipefail

swift --version
python3 --version
test -f Xcode/MPMM.xcodeproj/project.pbxproj
test -f Xcode/MPMM.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
test -f AGENTS.md
test -f progress.md
test -f .codex/cloud-setup.md
git status --short --branch
```

このscriptは非対話で再実行でき、秘密値を扱わない。

## 5. Maintenance script

`なし`

CloudではXcode/SPM依存を導入しないため、
キャッシュ再開時に更新する依存物がない。

## 6. 環境変数

`なし`

MPMMのGemini APIキーはiOSアプリ内でKeychainへ保存する。
Cloud agentの静的確認には不要であり、環境変数へ登録しない。

## 7. Secrets

`なし`

Gemini APIキー、Apple ID、署名証明書、Provisioning Profileは登録しない。
Cloud taskから外部API、本番サービス、個人データへ接続しない。

## 8. Agent internet access

推奨：`Off`

Setup phaseには依存ダウンロードがなく、
agent phaseの静的確認にも外部通信は不要。
許可domainの追加も不要。

## 9. 初回smoke task

次のpromptを使用する。

```text
このタスクではファイルを変更しないでください。
MPMMのCodex運用設定を読み、次を実行してください。

1. swift --versionとpython3 --versionで実測ランタイムを表示する
2. AGENTS.mdとprogress.mdを読み、現在地を1段落で要約する
3. 全tracked Swiftファイルを1ファイルずつswiftc -parseで構文解析する
4. .codexのJSON、TOML、Python hookを構文検証する
5. git diff --check、git status --short --branch、git diff --exit-codeを実行する

Xcode、iOS SDK、Simulatorがないため、iOSビルドやXCTestを
実行できたとは報告しないでください。
外部APIと本番サービスを呼び出さないでください。
```

実行コマンド：

```bash
swift --version
python3 --version

while IFS= read -r -d '' file; do
  swiftc -parse "$file"
done < <(git ls-files -z '*.swift')

python3 - <<'PY'
import json
import pathlib
import tomllib

root = pathlib.Path('.codex')
json.loads((root / 'hooks.json').read_text())
for path in root.rglob('*.toml'):
    with path.open('rb') as fh:
        tomllib.load(fh)
print('Codex JSON/TOML: PASS')
PY

python3 -m py_compile .codex/hooks/readme-drift-check.py
git diff --check
git status --short --branch
git diff --exit-code
```

`swiftc -parse`はファイルをまとめて渡さない。
このリポジトリには同名のSwiftファイルが複数あり、
一括指定するとファイル名衝突で失敗するため。

## 10. Cloud UIチェックリスト

1. Codexへサインインする
2. GitHubを接続し、`kenta2107sub-star/MPMM`へのアクセスを許可する
3. MPMM用environmentを作成する
4. Swiftを`5.10`、Pythonを`3.12`にする
5. Setup方式をManualにし、上記setup scriptを登録する
6. Maintenance script、環境変数、Secretsは空のままにする
7. Agent internet accessをOffにする
8. 設定保存後に画面を開き直し、保存内容を確認する
9. Codex運用コミットを含む`main`から初回smoke taskを実行する
10. 実測Swift、全検証結果、Git差分なしを確認する

## 11. 未確認事項と切り分け

未確認：

- Codex側のGitHubアクセス許可
- environmentの保存状態
- Cloud taskでの実測Swift・Pythonバージョン
- Cloud上での個別`swiftc -parse`結果
- Cloud上のJSON/TOML/Python hook検証結果
- task終了時のGit差分なし

失敗時：

- Swift 5.10またはPython 3.12と実測値が異なる場合、UI選択値と実測値を両方記録する
- `swiftc -parse`失敗時は、失敗したファイルとSwiftバージョンを記録する
- JSON/TOML/Python失敗時は、対象ファイルをローカルでも同じコマンドで再現する
- Xcode/iOS SDK不足はCloud固有の制約であり、setup scriptで代替導入しない

## 12. 公式仕様の確認先

- [Codex cloud](https://learn.chatgpt.com/docs/cloud)
- [Cloud environments](https://learn.chatgpt.com/docs/environments/cloud-environment)
- [openai/codex-universal](https://github.com/openai/codex-universal)

最終確認日：`2026-08-27`
