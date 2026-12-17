#!/bin/bash
# 組み立て直してから起動中の hui を止め、新しいものを起動する。
# 先にビルドしておくことで、hui が落ちている時間をプロセスの入れ替えだけに縮める。
# huid(ペインのプロセスを持つサーバ)は止めず、新しい hui がそれに繋ぎ直す。
# HuiServer を直したときなど、huid ごと作り直したいときは --reset を付ける(ペインのプロセスは全部終わる)。
#
# `op run --env-file=gh-infra.env -- scripts/dev.sh` のように ENV_MACOS_CERTIFICATE_P12 と
# ENV_MACOS_CERTIFICATE_PASSWORD が渡されていれば、release.yml の macos job と同じ手順で p12 を
# 一時 Keychain に入れ、その Developer ID で署名する。無ければ従来どおり ad-hoc 署名。
# ad-hoc 署名は cdhash がビルドごとに変わるので、TCC(ファイルとフォルダなど)の許可が
# huid の入れ替えのたびに外れる。Developer ID なら署名要件が安定して許可が残る。
set -euo pipefail
cd "$(dirname "$0")/.."

RESET=0
case "${1:-}" in
  "") ;;
  --reset) RESET=1 ;;
  *) echo "usage: scripts/dev.sh [--reset]" >&2; exit 2 ;;
esac

APP=build/hui.app
NEXT=build/hui.app.next

# release.yml の "Import the signing certificate" と同じ。違いは、手元の Keychain 検索リストを
# 書き換えたままにしないよう元に戻し、一時 Keychain を消すこと。
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -n "${ENV_MACOS_CERTIFICATE_P12:-}" ] || [ -n "${ENV_MACOS_CERTIFICATE_PASSWORD:-}" ]; then
  : "${ENV_MACOS_CERTIFICATE_P12:?ENV_MACOS_CERTIFICATE_P12 is not set}"
  : "${ENV_MACOS_CERTIFICATE_PASSWORD:?ENV_MACOS_CERTIFICATE_PASSWORD is not set}"
  tmp=$(mktemp -d)
  keychain="$tmp/build.keychain-db"
  # 元の検索リストは引用符付きで 1 行 1 件(macOS の bash 3.2 には mapfile が無い)
  original_keychains=()
  while IFS= read -r line; do
    original_keychains+=("$line")
  done < <(security list-keychains -d user | sed 's/^ *"\(.*\)"$/\1/')
  cleanup() {
    security list-keychains -d user -s ${original_keychains[@]+"${original_keychains[@]}"} || true
    security delete-keychain "$keychain" 2>/dev/null || true
    rm -rf "$tmp"
  }
  trap cleanup EXIT
  password=$(uuidgen)
  security create-keychain -p "$password" "$keychain"
  security set-keychain-settings -lut 21600 "$keychain"
  security unlock-keychain -p "$password" "$keychain"
  printf '%s' "$ENV_MACOS_CERTIFICATE_P12" | base64 --decode > "$tmp/cert.p12"
  security import "$tmp/cert.p12" -k "$keychain" -P "$ENV_MACOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
  rm -f "$tmp/cert.p12"
  security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
  security list-keychains -d user -s "$keychain" ${original_keychains[@]+"${original_keychains[@]}"}
  CODESIGN_IDENTITY=$(security find-identity -v -p codesigning "$keychain" \
    | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
  if [ -z "$CODESIGN_IDENTITY" ]; then
    echo "error: no Developer ID Application identity found in the imported p12" >&2
    exit 1
  fi
  echo "signing with: $CODESIGN_IDENTITY"
fi

# 動作中の hui はその bundle から hui-attach を起動し続けるので、別の場所に組んでから入れ替える
rm -rf "$NEXT"
APP="$NEXT" CODESIGN_IDENTITY="$CODESIGN_IDENTITY" scripts/bundle.sh

killall hui 2>/dev/null || true
# 旧プロセスが確実に終わってから入れ替える(終わる前に open すると旧 hui が前面に出るだけ)
while pgrep -x hui >/dev/null; do sleep 0.1; done

rm -rf "$APP"
mv "$NEXT" "$APP"

if [ "$RESET" = 0 ]; then
  open "$APP"
  exit 0
fi

# hui が生きたまま huid を止めると、ペインの終了通知で保存した構成が畳まれてしまうので、hui が終わってから止める
huid=.build/debug/huid
[ -x "$huid" ] || huid="$APP/Contents/Helpers/hui Helper.app/Contents/MacOS/huid"
if [ -z "${HUI_PANE:-}" ]; then
  "$huid" --shutdown
  open "$APP"
  exit 0
fi

# hui のペインから実行していると、huid を止めた時点でこのシェルごと SIGHUP で終わり open まで届かない。
# bundle は入れ替え済みなので、止めて開く部分だけを切り離して続けさせる
log=build/dev-reset.log
nohup sh -c '"$1" --shutdown && open "$2"' sh "$huid" "$APP" >"$log" 2>&1 &
echo "huid を止めて $APP を開きます(このペインも終わります。ログ: $log)"
