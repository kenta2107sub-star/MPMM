# 作業進捗

> このファイルはCodexが更新する。
> セッション再開時は既存の進捗を維持し、現在地から再開する。

プロジェクト名：`MPMM`

開始日：`2026-08-26`（最初のGitコミット日）

Codex運用導入日：`2026-08-27`

---

## 現在のフェーズ

```
既存プロジェクト移行・現状確認中
最終更新：2026-08-31
```

実装、設計書、テストレポート、コードレビューレポートは既存。
ただし、現在のcheckoutに対する総合再検証は未実施。

---

## Git・クラウドの状態

| 項目 | 状態・値 |
|---|---|
| Git初期化 | 完了（GitHubからclone済み） |
| GitHub接続 | `origin`接続済み |
| origin URL | `https://github.com/kenta2107sub-star/MPMM` |
| 既定ブランチ | `main`（`origin/main`を追跡） |
| Codex Cloud手順 | `.codex/cloud-setup.md`作成済み |
| Cloud指示読込ゲート | ローカル導入・検証済み。Cloud taskでは未実測 |
| Codex Cloud GitHubアクセス | 未接続・未確認（Git remote接続とは別） |
| Codex Cloud environment | 未作成 |
| Cloud setup方式 | Manual（静的確認専用） |
| Cloudランタイム | UI推奨値：Swift 5.10・Python 3.12 / task実測値：未確認 |
| Cloud smoke task | 未実行 |
| Agent internet access | Off推奨 |
| Codex Security実行方式 | Plugin利用可能・この移行では未実行 |
| 夜間実行方式 | 未決定 |
| `codex/*` Pushの継続許可 | 未回答 |
| PR作成の継続許可 | 未回答 |
| 今回のmain Push | 未許可・未実行 |
| ローカルworktree | 未設定 |

Cloud状態：`強制ゲートとセットアップ手順をローカル整備済み（接続・実行未確認）`

Cloud task用の必須文書読込、開始ブランチ・40桁SHAの照合、
変更前の停止条件、禁止操作、最終報告形式をローカル文書へ反映した。
GitHubアクセス、environment、Cloudランタイム、smoke taskは実測していない。

---

## 設計書・実装の状態

- [x] `design/MPMM_requirements.md`（既存）
- [x] `design/MPMM_architecture.md`（既存）
- [x] `design/MPMM_setup.md`（既存）
- [x] `design/MPMM_basic_design.md`（既存）
- [x] `design/MPMM_detailed_design.md`（既存）
- [ ] `design/MPMM_business.md`（未作成。個人利用のため必要性未確認）
- [x] iOSアプリ、Widget、Share Extension、Watchターゲットの実装が存在
- [ ] 現行実装と全設計書の整合性を現在のcheckoutで再確認

Watch機能は既存READMEとsetup.mdで保留中と記録されている。
ファイルの存在と、動作確認済みの状態は区別する。

---

## README最新化の状態

```
最終更新：既存READMEのGit履歴上の更新日は未分離
最終確認したタスク：Codex運用導入
```

| 日付 | 契機となった変更 | READMEの対応 |
|---|---|---|
| 2026-08-27 | Codex運用文書のみ追加 | 製品仕様変更なしのため更新対象外 |

READMEドリフト検出：`有効`

---

## 品質ループの状態

既存資料：

- `test_report.md`：2026-08-01時点でXCTest 15件PASSの記録あり
- `code_review_report.md`：必須修正4件の対応記録と、修正推奨5件あり
- 現在のcheckout：製品コードを変更していないため、この移行では製品テスト未実施

既存レポートの結果を、現在の環境での再検証結果とは扱わない。

---

## 直近の決定事項

| 日付 | 内容 |
|---|---|
| 2026-08-27 | 既存`.claude/`を保持し、Codex運用文書を追加する |
| 2026-08-27 | Codex CloudはLinux上の静的確認専用とし、iOSビルド・XCTest・実機検証はローカルMacで行う |
| 2026-08-27 | mainへのPushはユーザーの明示承認後に行う |
| 2026-08-31 | Cloud強制ゲートを追加し、既存フェーズとCloud未接続・未検証の状態を維持する |
| 2026-08-31 | 今回はローカルコミットまでとし、mainへのPush、PR、environment操作、Cloud taskは行わない |

---

## 未回答の要確認事項

| 日付 | 発生元 | 内容 | 状態 |
|---|---|---|---|
| 2026-08-27 | 既存プロジェクト移行 | 最初に取り組む改修内容 | 未回答 |

---

## ブロッカー

なし。

Codex CloudではXcodeとiOS SDKを使えないため、
iOS固有のビルド・テスト・実操作はローカルMacで行う。

---

## 次のアクション

1. ユーザーから最初の改修内容を確認する
2. 関係する設計書と現行実装の整合性を確認する
3. 設計書を先に更新し、承認後に実装する
