#!/bin/bash
# xcodebuild の記録から、テストの件数と失敗の理由を取り出す。.github/workflows/ios-tests.yml から呼ぶ。
#
# 使い方: bash Tools/check/ci-summary.sh <test|build> <記録のファイル>
# 結果は集計ページのほか、ログを開かずに API で読める「注釈」にも出す（クラウドの Claude が理由を読むため）。
set -u
KIND="$1" LOG="$2"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"

# 注釈は1つの行に書く。改行と % は決まった書き方に置き換える
annotate() { printf '::%s title=%s::%s\n' "$1" "$2" "$(printf '%s' "$3" | awk '{gsub(/%/, "%25"); printf "%s%s", (NR > 1 ? "%0A" : ""), $0}')"; }

[ -f "$LOG" ] || { annotate error "$KIND" "xcodebuild の記録がありません"; exit 1; }
problems="$(grep -E "^Test Case .* failed|\.swift:[0-9]+:.*error:|^(xcodebuild: )?error:|^ld: |^\*\* .* FAILED \*\*" "$LOG" | sort -u | sed "s#${GITHUB_WORKSPACE:-/no-workspace}/##g" | head -50)"
[ -z "$problems" ] || annotate error "失敗の理由" "$problems"

if [ "$KIND" = test ]; then
  # 件数の行はまとまりごとに出るため、いちばん多いものを全体とみなす。
  count="$(sed -nE 's/.*Executed ([0-9]+) tests?,.*/\1/p' "$LOG" | sort -n | tail -1)"
  annotate notice "テストの件数" "実行したテスト：${count:-0}件"
  echo "実行したテスト：${count:-0}件" >> "$SUMMARY"
fi
{ echo '```'; printf '%s\n' "$problems"; echo '```'; } >> "$SUMMARY"

# 1件も動いていないのに成功と見せない。
[ "$KIND" != test ] || [ "${count:-0}" -gt 0 ]
