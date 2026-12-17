#!/bin/bash
# huid が端末状態を持つための libghostty-vt を release tarball から組み、vendor/ghostty-vt/<os>-<arch> に置く。
#   vendor/ghostty-vt/<os>-<arch>/include/ghostty/vt.h
#   vendor/ghostty-vt/<os>-<arch>/lib/libghostty-vt.a
#   vendor/ghostty-vt/<os>-<arch>/licenses/<名前>/LICENSE*
#   vendor/ghostty-vt/<os>-<arch>/third-party.json   依存の名前・版・ライセンス(scripts/sbom.py が読む)
# ヘッダは OS に依らないので、SwiftPM の CGhosttyVT の公開ヘッダとして Sources/CGhosttyVT/include/ghostty にも写す
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=1.1.0
BASE_URL="https://release.files.ghostty.org/libghostty-vt/$VERSION"
SRC_NAME="libghostty-vt-$VERSION"
DEPS_NAME="libghostty-vt-$VERSION-deps"
SRC_SHA256=e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570
DEPS_SHA256=a4165a3ad16193a0740eb77d1b1379d43cfd90f42d42a89bf74ce21794eb5ac8

# 作業ツリーを Mac と Linux で共有しても互いの .a を消さないよう、OS / arch ごとのディレクトリに分ける
PLATFORM="$(uname -s)-$(uname -m)"
OUT="vendor/ghostty-vt/$PLATFORM"
STAMP="$VERSION $PLATFORM cpu=baseline"
HEADERS=Sources/CGhosttyVT/include/ghostty
sync_headers() {
  rm -rf "$HEADERS"
  cp -R "$OUT/include/ghostty" "$HEADERS"
}
if [ "$(cat "$OUT/VERSION" 2>/dev/null || true)" = "$STAMP" ] && [ -f "$OUT/lib/libghostty-vt.a" ] && [ -f "$OUT/third-party.json" ]; then
  sync_headers
  echo "$OUT is up to date ($STAMP)"
  exit 0
fi
if ! command -v zig >/dev/null; then
  echo "error: zig が無い。zig 0.17.0 を入れること (macOS は 'brew install zig')" >&2
  exit 1
fi

WORK="$PWD/.build/ghostty-vt-src-$PLATFORM"
rm -rf "$WORK"
mkdir -p "$WORK"
# zig 自身の HTTP クライアントは proxy 越しに失敗する環境があるので、依存は deps tarball から
# --system で渡し、取得は curl に任せる
for name in "$SRC_NAME" "$DEPS_NAME"; do
  curl -fsSL --retry 3 -o "$WORK/$name.tar.gz" "$BASE_URL/$name.tar.gz"
done
sums="$SRC_SHA256  $SRC_NAME.tar.gz
$DEPS_SHA256  $DEPS_NAME.tar.gz"
if command -v sha256sum >/dev/null; then
  (cd "$WORK" && echo "$sums" | sha256sum -c -)
else
  (cd "$WORK" && echo "$sums" | shasum -a 256 -c -)
fi
tar xzf "$WORK/$SRC_NAME.tar.gz" -C "$WORK"
tar xzf "$WORK/$DEPS_NAME.tar.gz" -C "$WORK"

# 共有の zig cache に残った別版の依存を拾わないよう、毎回空の cache で組む
(
  cd "$WORK/$SRC_NAME"
  # tarball には .git が無いので、Ghostty のビルドが版を調べる git は親にある hui のリポジトリを拾う。HEAD に hui の
  # タグが付いている(リリース)と「タグが自分の版と合わない」と panic するので、$WORK より上を探させない
  # 既定の native だと組んだ機械の命令(AVX-512 など)が入り、CI のキャッシュを別の CPU の runner で使うと SIGILL で落ちる
  GIT_CEILING_DIRECTORIES="$WORK" ZIG_GLOBAL_CACHE_DIR="$WORK/zig-cache" zig build --prefix "$WORK/out" --system "../$DEPS_NAME" -Doptimize=ReleaseFast -Dcpu=baseline
)

rm -rf "$OUT"
mkdir -p "$OUT/lib"
cp -R "$WORK/out/include" "$OUT/include"
# .so / .dylib を同じディレクトリに置くとリンカが共有ライブラリのほうを選び、実行時に見つからなくなる
cp "$WORK/out/lib/libghostty-vt.a" "$OUT/lib/"

mkdir -p "$OUT/licenses/libghostty-vt"
cp "$WORK/$SRC_NAME/LICENSE" "$OUT/licenses/libghostty-vt/"
cp "$WORK/$SRC_NAME/deps/libghostty-vt-third-party.json" "$OUT/third-party.json"
# linked の依存だけが libghostty-vt.a に入る。vendored は tarball 内の path、zig-package は deps の <hash> にある
python3 -I - "$WORK/$SRC_NAME/deps/libghostty-vt-third-party.json" <<'EOF' |
import json, sys
for e in json.load(open(sys.argv[1]))["third_party"]:
    if e["use"] != "linked":
        continue
    if "path" in e:
        print(e["name"], "src", e["path"])
    else:
        print(e["name"], "deps", e["hash"])
EOF
while read -r name kind rel; do
  case "$kind" in
    src) dir="$WORK/$SRC_NAME/$rel" ;;
    deps) dir="$WORK/$DEPS_NAME/$rel" ;;
  esac
  found=0
  for f in "$dir"/LICENSE*; do
    [ -f "$f" ] || continue
    mkdir -p "$OUT/licenses/$name"
    cp "$f" "$OUT/licenses/$name/"
    found=1
  done
  if [ "$found" = 0 ]; then
    echo "error: no LICENSE file for $name in $dir" >&2
    exit 1
  fi
done

sync_headers
echo "$STAMP" > "$OUT/VERSION"
echo "built $OUT ($STAMP)"
