#!/bin/bash
# hui.app に同梱する第三者ライセンスの本文を DEST に集める。bundle.sh から呼ぶ。
#
#   scripts/third-party-licenses.sh "$PWD/build/hui.app/Contents/Resources/ThirdPartyLicenses"
#
# 集めるのは SwiftPM の依存(Package.resolved の各 pin)と Ghostty 自身。libghostty に静的リンクされる
# Ghostty の依存と同梱リソース(freetype、libintl、埋め込みフォント、シェル統合など)は scripts/build-ghostty.sh が、
# huid に静的リンクする libghostty-vt とその依存は scripts/build-ghostty-vt.sh が集めたものを使う。
# swift build 後(.build/checkouts がある状態)で、submodule vendor/ghostty が取れていて、
# その 2 つのスクリプトを回した後でないと動かない。
set -euo pipefail
cd "$(dirname "$0")/.."

DEST="${1:-}"
if [ -z "$DEST" ]; then
  echo "usage: third-party-licenses.sh DEST" >&2
  exit 2
fi
# この後リポジトリルートに cd した状態で rm -rf "$DEST" するので、相対パスだと呼び出し元の
# つもりと違う場所を消しかねない。
case "$DEST" in
  /*) ;;
  *)
    echo "error: DEST must be an absolute path (got '$DEST')" >&2
    exit 2
    ;;
esac
CHECKOUTS="${CHECKOUTS:-.build/checkouts}"

rm -rf "$DEST"
mkdir -p "$DEST"

# checkouts を glob せず Package.resolved を正とする。resolved から外れた古い checkout が
# 残っていても拾わないため。
identities=$(sed -n 's/^ *"identity" : "\(.*\)",$/\1/p' Package.resolved)
if [ -z "$identities" ]; then
  echo "error: no identities found in Package.resolved" >&2
  exit 1
fi
for id in $identities; do
  # identity は小文字化されているが checkout のディレクトリはリポジトリ名そのまま
  # (tomldecoder vs TOMLDecoder)。macOS の FS は区別しないが Linux では一致しない。
  # pipefail + set -e で find の失敗がそのまま中断になると、下の分かりやすいエラーに届かない
  src=$(find "$CHECKOUTS" -mindepth 1 -maxdepth 1 -type d -iname "$id" 2>/dev/null | head -1 || true)
  if [ -z "$src" ]; then
    echo "error: $CHECKOUTS/$id is missing; run swift build first" >&2
    exit 1
  fi
  found=0
  for f in "$src"/LICENSE* "$src"/NOTICE*; do
    [ -f "$f" ] || continue
    mkdir -p "$DEST/$id"
    cp "$f" "$DEST/$id/"
    found=1
  done
  if [ "$found" = 0 ]; then
    echo "error: no LICENSE file in $src" >&2
    exit 1
  fi
done

# Ghostty は SwiftPM ではなく submodule から GhosttyKit を組んでいるので別に拾う
if [ ! -f vendor/ghostty/LICENSE ]; then
  echo "error: vendor/ghostty/LICENSE is missing; run 'git submodule update --init' first" >&2
  exit 1
fi
mkdir -p "$DEST/ghostty"
cp vendor/ghostty/LICENSE "$DEST/ghostty/"

ghostty_licenses=vendor/ghostty-resources/licenses
if [ ! -d "$ghostty_licenses" ]; then
  echo "error: $ghostty_licenses is missing; run 'scripts/build-ghostty.sh --licenses-only' first" >&2
  exit 1
fi
mkdir -p "$DEST/ghostty-deps"
cp -R "$ghostty_licenses"/. "$DEST/ghostty-deps/"

vt_licenses="vendor/ghostty-vt/$(uname -s)-$(uname -m)/licenses"
if [ ! -d "$vt_licenses" ]; then
  echo "error: $vt_licenses is missing; run scripts/build-ghostty-vt.sh first" >&2
  exit 1
fi
mkdir -p "$DEST/ghostty-vt"
cp -R "$vt_licenses"/. "$DEST/ghostty-vt/"
