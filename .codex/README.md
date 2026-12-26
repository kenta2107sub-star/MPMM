# MPMMのCodex運用ファイル

このディレクトリは、既存のiOSプロジェクト`MPMM`を
Codexで継続開発するための設定と手順を管理する。

- `config.toml`：モデルとカスタムエージェントの設定
- `agents/`：工程別カスタムエージェント
- `hooks.json` / `hooks/`：`progress.md`とREADMEの更新漏れ防止
- `flow.md`：Phase 0〜8と運用フェーズの手順
- `capabilities.md`：利用するスキルとCodex機能
- `quality-rules.md`：品質・セキュリティ規則
- `cloud-setup.md`：MPMM向けCodex Cloud設定手順

## セッション再開

1. リポジトリ直下の`progress.md`を読む
2. `git status --short --branch`で既存変更を確認する
3. `progress.md`の「次のアクション」から再開する

`/start`は開始キーワードとして利用できるが、
このリポジトリは既存プロジェクトとして移行済みである。
`/start`を受け取ってもPhase 0へ戻したり、進捗を初期化したりしない。

プロジェクトを信頼しない場合、`.codex/config.toml`、
カスタムエージェント、プロジェクトローカルhooksは読み込まれない。

## Gitと既存Claude Code設定

GitHubの`origin`は次へ接続済み。

```text
https://github.com/kenta2107sub-star/MPMM
```

`AGENTS.md`、`progress.md`、`.codex/`はGit管理する。
`CLAUDE.md`と`.claude/`はClaude Code用の設定で、
Codex側から削除、改名、上書きしない。

mainへのPush、PRのマージ、本番相当の外部操作は、
ユーザーの明示承認後に行う。

## MPMMの検証境界

MPMMはiOS 17以降向けのSwiftUIアプリで、
完全なビルドとXCTestにはmacOS、Xcode、iOS SDKが必要。

Codex CloudはLinuxコンテナのため、
Swift構文、運用設定、文書、Git差分の静的確認に限定する。
Cloudの静的確認を、iOSビルド・XCTest・実機操作の代替にしない。

製品コードや実行可能成果物をユーザーへ提示する前に、
`flow.md`の「ユーザー提示前の事前検証ゲート」を実施する。
実機を使えない場合は`LIMITED`として未検証範囲を明記する。

## Codex Cloud

`.codex/cloud-setup.md`は、Cloud environmentへ自動適用される設定ではない。
記載内容をCodexのenvironment設定へ入力して使う。

現在は手順作成済みで、次は未実施。

- Codex側のGitHubアクセス許可
- MPMM用environmentの作成
- setup scriptの保存
- 変更禁止のsmoke task

CloudはGitHub上のコミットをcheckoutするため、
このCodex運用コミットをPushするまではCloud検証を開始しない。
