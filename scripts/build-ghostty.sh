#!/bin/bash
# Ghostty の submodule から GhosttyKit.xcframework とリソースを作る。
#
#   scripts/build-ghostty.sh                  ビルドして vendor/ に置く
#   scripts/build-ghostty.sh --licenses-only  ビルド済みの vendor/ghostty から、ライセンス本文だけを集め直す
set -euo pipefail
cd "$(dirname "$0")/.."

# GhosttyKit に静的リンクされる依存と、同梱するリソース(シェル統合、埋め込みフォント)のライセンス本文を
# vendor/ghostty-resources/licenses/<名前>/ に集める。zig が取得した依存は vendor/ghostty/zig-pkg/<hash> に
# あるので、ビルドの後でないと集められない。
collect_licenses() {
  local out=vendor/ghostty-resources/licenses
  local pkgs=vendor/ghostty/zig-pkg
  # macOS の GhosttyKit に必ず入るもの。取得されていなければ、本文を欠いたまま進めずに止める
  local required="breakpad freetype gettext glslang highway imgui jetbrains_mono libpng libxev
    nerd_fonts_symbols_only oniguruma sentry spirv_cross uucode vaxis wuffs z2d zf zig_objc zigimg zlib"
  rm -rf "$out"
  mkdir -p "$out"

  # 依存の名前と zig-pkg のディレクトリ名(hash)の対応
  python3 -I -c 'import json, sys
for package_hash, entry in json.load(open(sys.argv[1])).items():
    print(entry["name"], package_hash)' vendor/ghostty/build.zig.zon.json >"$out/.packages"

  local name hash dir f found
  while read -r name hash; do
    dir="$pkgs/$hash"
    # Linux 向けの依存(gtk、wayland など)は macOS のビルドでは取得されない
    [ -d "$dir" ] || continue
    found=0
    for f in "$dir"/LICENSE* "$dir"/COPYING* "$dir"/NOTICE* "$dir"/OFL*; do
      [ -e "$f" ] || continue
      mkdir -p "$out/$name"
      cp -R "$f" "$out/$name/"
      found=1
    done
    if [ "$found" = 1 ]; then
      required=$(echo "$required" | tr -s ' \n' '\n\n' | grep -vx "$name" || true)
    fi
  done <"$out/.packages"
  rm "$out/.packages"
  required=$(echo "$required" | tr -s ' \n' '  ' | sed 's/^ *//; s/ *$//')
  if [ -n "$required" ]; then
    echo "error: no license files found in $pkgs for: $required" >&2
    exit 1
  fi

  # libintl は gettext の一部で LGPL。tarball の直下にあるのは GPL の本文だけなので別に拾う
  cp "$pkgs"/*/gettext-runtime/intl/COPYING.LIB "$out/gettext/"

  mkdir -p "$out/fonts" "$out/nerd-fonts" "$out/shell-integration"
  cp vendor/ghostty/src/font/res/README.md vendor/ghostty/src/font/res/*.txt "$out/fonts/"
  cp vendor/ghostty/vendor/nerd-fonts/LICENSE "$out/nerd-fonts/"
  # シェル統合のスクリプトは Kitty 由来で GPLv3(各ファイルの冒頭に書いてある)。Ghostty の配布物には
  # 本文が付いてこないので、同じ本文である gettext の COPYING を使う
  if ! grep -q 'GNU GENERAL PUBLIC LICENSE' "$out/gettext/COPYING" || ! grep -q 'Version 3, 29 June 2007' "$out/gettext/COPYING"; then
    echo "error: $out/gettext/COPYING is not the GPLv3 text" >&2
    exit 1
  fi
  cp "$out/gettext/COPYING" "$out/shell-integration/GPL-3.0.txt"
}

if [ ! -f vendor/ghostty/build.zig ]; then
  echo "error: vendor/ghostty が空。'git submodule update --init' を実行すること" >&2
  exit 1
fi
if [ "${1:-}" = "--licenses-only" ]; then
  if [ ! -d vendor/ghostty-resources/ghostty ] || [ ! -d vendor/ghostty/zig-pkg ]; then
    echo "error: GhosttyKit が未ビルド。引数なしで scripts/build-ghostty.sh を実行すること" >&2
    exit 1
  fi
  collect_licenses
  echo "collected vendor/ghostty-resources/licenses"
  exit 0
fi
if ! command -v zig >/dev/null; then
  echo "error: zig が無い。'brew install zig' で入れること (Ghostty v1.4.0 は zig 0.17 が必要)" >&2
  exit 1
fi

cd vendor/ghostty
# emit-macos-app は xcframework を出すとき既定で真になり、hui には要らない Ghostty.app まで xcodebuild で組む。
# リソース(zig-out/share/ghostty)は xcframework 側で出るので切ってよい
zig build -Demit-xcframework=true -Demit-macos-app=false -Dxcframework-target=native -Doptimize=ReleaseFast

rm -rf ../GhosttyKit.xcframework ../ghostty-resources
cp -R macos/GhosttyKit.xcframework ../
# libghostty は GHOSTTY_RESOURCES_DIR(share/ghostty)の隣の terminfo を子プロセスの TERMINFO にするので、
# share/ と同じ並びで両方を持つ(Ghostty.app の Contents/Resources も同じ形)
mkdir ../ghostty-resources
cp -R zig-out/share/ghostty ../ghostty-resources/ghostty
cp -R zig-out/share/terminfo ../ghostty-resources/terminfo
cd ../..
collect_licenses
echo "built vendor/GhosttyKit.xcframework, vendor/ghostty-resources/{ghostty,terminfo,licenses}"
