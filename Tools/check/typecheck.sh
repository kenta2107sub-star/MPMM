#!/bin/bash
# アプリ・テスト・ウィジェット・共有拡張の Swift の型を検査する。アプリは作らず、テストも動かさない。
#
# 使い方: bash Tools/check/typecheck.sh   （Mac だけ。最初の1回は10分ほど、その後は1〜2分）
# 終了コード: 0＝誤りなし、1＝誤りあり、2＝検査できなかった
#
# xcodebuild を使わないので、Claude Code のサンドボックスの中でも動く。
# 依存パッケージ（WhisperKit など）は、Xcode が前に作ったものを読む。
# Watch アプリは対象外。
set -u
[ "$(uname)" = Darwin ] || { echo "Mac でだけ動きます。クラウドでは Tools/check/ci-wait.sh で GitHub の結果を見てください"; exit 2; }
ROOT="$(cd "$(dirname "$0")/../.." && pwd)" && cd "$ROOT" || exit 2
XCODE=/Applications/Xcode.app/Contents/Developer
SWIFTC="$XCODE/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
PHONE="$XCODE/Platforms/iPhoneOS.platform/Developer"
[ -x "$SWIFTC" ] || { echo "Xcode が見つかりません: $XCODE"; exit 2; }

BUILT=""
for d in "$HOME"/Library/Developer/Xcode/DerivedData/MPMM-*; do
  [ -d "$d/Build/Products/Debug-iphoneos/WhisperKit.swiftmodule" ] && BUILT="$d"
done
[ -n "$BUILT" ] || { echo "依存パッケージがありません。Xcode で MPMM を iPhone 向け（Debug）に1回ビルドしてください"; exit 2; }
LIBS="$BUILT/Build/Products/Debug-iphoneos"

CMARK=()
while IFS= read -r map; do
  CMARK+=(-Xcc "-fmodule-map-file=$map" -Xcc "-I$(dirname "$map")")
done < <(find "$BUILT/SourcePackages/checkouts/swift-cmark" -name module.modulemap)

OUT="$(mktemp -d "${TMPDIR:-/tmp}/mpmm-typecheck.XXXXXX")" || exit 2
trap 'rm -rf "${OUT:?}"' EXIT
CACHE="${TMPDIR:-/tmp}/mpmm-typecheck-modules"

# check <名前> <記録> <swiftc への指定...>
check() {
  local name="$1" log="$OUT/$2.log" code
  shift 2
  "$SWIFTC" -typecheck -sdk "$PHONE/SDKs/iPhoneOS.sdk" -target arm64-apple-ios17.0 -swift-version 5 \
    -continue-building-after-errors -D DEBUG -module-cache-path "$CACHE" "$@" >"$log" 2>&1
  code=$?
  # 「error: fatalError」は、ほかの誤りのまとめとして出るだけの行
  grep 'error:' "$log" | grep -v '^error: fatalError$' | sort -u > "$log.errors"
  echo "$name: 終了コード $code、誤り $(wc -l < "$log.errors" | tr -d ' ')件"
  sed -e "s#$ROOT/##" -e "s#$OUT/tests/#MPMM/Tests/#" "$log.errors" | head -40
  # 誤りの行がないのに失敗したら、理由が分かるように末尾を出す
  [ $code = 0 ] || [ -s "$log.errors" ] || tail -5 "$log"
  return $code
}

app_and_tests() {
  local files=() f
  mkdir -p "$OUT/tests"
  while IFS= read -r f; do files+=("$f"); done < <(find MPMM -name '*.swift' -not -path 'MPMM/Tests/*')
  # テストはアプリと同じまとまりとして検査するので、アプリを読み込む行だけを空にした写しを使う
  for f in MPMM/Tests/*.swift; do
    sed 's/^@testable import MPMM$//' "$f" > "$OUT/tests/$(basename "$f")"
    files+=("$OUT/tests/$(basename "$f")")
  done
  check "アプリとテスト" app -D APP_TARGET -module-name MPMM -I "$LIBS" -F "$LIBS" "${CMARK[@]}" \
    -F "$PHONE/Library/Frameworks" -I "$PHONE/usr/lib" "${files[@]}"
}

app_and_tests & app=$!
check "ウィジェット" widget -application-extension -module-name MPMMWidget \
  MPMMWidget/*.swift MPMM/Activity/*.swift & widget=$!
check "共有拡張" share -application-extension -module-name MPMMShareExtension \
  Xcode/MPMMShareExtension/*.swift MPMM/Services/PendingImportService.swift & share=$!

result=0
for part in $app $widget $share; do wait "$part" || result=1; done
[ $result = 0 ] && echo "結果: 成功" || echo "結果: 失敗"
exit $result
