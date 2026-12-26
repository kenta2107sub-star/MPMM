#!/bin/bash
# GitHub Actions のテストと Release ビルドの終了を待ち、件数と失敗の理由を表示する。Mac とクラウドの両方で使う。
#
# 使い方: bash Tools/check/ci-wait.sh [コミット] [枝]   （省くと、今のコミットと今の枝）
#   push した後に、裏で動かす。終わるまで10〜20分かかる
# 終了コード: 0＝成功、1＝失敗か打ち切り、2＝確かめられなかった
#
# 失敗の理由は「注釈」から読む。ログの置き場は、クラウドからは通信できない見込みのため。
set -u
SHA="$(git rev-parse --verify --quiet "${1:-HEAD}^{commit}")" || SHA="${1:-}"
BRANCH="${2:-$(git branch --show-current)}"
[[ "$SHA" =~ ^[0-9a-f]{40}$ ]] || { echo "コミットが見つかりません: ${1:-HEAD}"; exit 2; }
[ -n "$BRANCH" ] || { echo "枝が分かりません。2つ目に枝の名前を付けてください"; exit 2; }
REPO=repos/kenta2107sub-star/MPMM

# クラウドの gh は認証つきで使える。Mac の gh はサンドボックスの中で失敗するので、公開の情報を curl で読む
get() {
  if [ "${CLAUDE_CODE_REMOTE:-}" = true ]; then
    gh api "$REPO/$1" 2>/dev/null
  else
    curl -fsS -m 20 "https://api.github.com/$REPO/$1" 2>/dev/null
  fi
}

show_jobs() {
  local id name conclusion
  get "actions/runs/$1/jobs" | python3 -I -c '
import json, sys
for job in json.load(sys.stdin)["jobs"]:
    print(job["id"], job["conclusion"], job["name"], sep="\t")' |
  while IFS=$'\t' read -r id conclusion name; do
    echo "■ $name: $conclusion"
    get "check-runs/$id/annotations" | python3 -I -c '
import json, sys
for note in json.load(sys.stdin):
    print("  [%s] %s" % (note["annotation_level"], note["message"].replace("\n", "\n    ")))'
  done
}

last="" missing=0 unread=0
for _ in $(seq 1 60); do
  state="$(get "actions/workflows/ios-tests.yml/runs?head_sha=$SHA&branch=$BRANCH&per_page=1" | python3 -I -c '
import json, sys
try:
    runs = json.load(sys.stdin)["workflow_runs"]
    print(runs[0]["id"], runs[0]["status"], runs[0]["conclusion"]) if runs else print("none")
except (ValueError, KeyError):
    print("unread")')"
  [ "$state" = "$last" ] || { echo "$(date +%H:%M) ${SHA:0:7} $BRANCH: $state"; last="$state"; }
  case "$state" in
    *" completed "*)
      id="${state%% *}"
      # やり直した直後は、前の回の失敗が返ることがある。少し置いて、本当に終わっているかを見る
      if [ "${state##* }" != success ]; then
        sleep 30
        get "actions/runs/$id" | grep -qE '"status": *"completed"' || continue
      fi
      show_jobs "$id"
      echo "https://github.com/kenta2107sub-star/MPMM/actions/runs/$id"
      [ "${state##* }" = success ] && { echo "結果: 成功"; exit 0; }
      echo "結果: 失敗（${state##* }）"; exit 1 ;;
    none)
      missing=$((missing + 1))
      [ $missing -lt 4 ] || { echo "テストが始まっていません。push したか、アプリに関わる変更があるか（文書だけでは動かない）を確かめてください"; exit 2; } ;;
    unread)
      unread=$((unread + 1))
      [ $unread -lt 5 ] || { echo "GitHub の情報を読めません"; exit 2; } ;;
  esac
  sleep 70
done
echo "70分待っても終わりませんでした"
exit 2
