#!/bin/bash
# swift build の成果物から hui.app を組み立てる。
# CODESIGN_IDENTITY を指定すると ad-hoc 署名の代わりにその証明書で署名する。
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(sed -n 's/^ *public static let version = "\([^"]*\)"$/\1/p' Sources/HuiCore/Version.swift)
if [ -z "$VERSION" ]; then
  echo "error: cannot read Hui.version from Sources/HuiCore/Version.swift" >&2
  exit 1
fi
# 出力先は APP で差し替えられる(dev.sh は動作中の hui を壊さないよう別の場所に組んでから入れ替える)
APP="${APP:-build/hui.app}"
BUNDLE_ID=com.akiym.hui
# huid を包む入れ子の app。huid はペインのプログラムの責任プロセスになり、許可ダイアログや Little Snitch に名前が出るので、
# 素の実行ファイルではなく名前とアイコンのある app にする。場所と名前は HelperBundle(HuiServer)と合わせる
HELPER="$APP/Contents/Helpers/hui Helper.app"
IDENTITY="${CODESIGN_IDENTITY:--}"

if [ ! -d vendor/GhosttyKit.xcframework ] || [ ! -d vendor/ghostty-resources/ghostty ] || [ ! -d vendor/ghostty-resources/terminfo ]; then
  echo "error: GhosttyKit が未ビルド。先に scripts/build-ghostty.sh を実行すること" >&2
  exit 1
fi

scripts/build-ghostty-vt.sh
swift build -c release

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/hui "$APP/Contents/MacOS/hui"
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
cp .build/release/huid "$HELPER/Contents/MacOS/huid"
cp .build/release/hui-attach "$APP/Contents/MacOS/hui-attach"
cp .build/release/huictl "$APP/Contents/MacOS/huictl"
# terminfo は ghostty の隣に置く。libghostty が子プロセスの TERMINFO を <GHOSTTY_RESOURCES_DIR>/../terminfo に
# 組み、実行ファイル相対の探索も Contents/Resources/terminfo/78/xterm-ghostty を目印にするため。
# symlink にしない(dangling だと codesign の再署名が No such file or directory で落ちる)
cp -R vendor/ghostty-resources/ghostty "$APP/Contents/Resources/ghostty"
cp -R vendor/ghostty-resources/terminfo "$APP/Contents/Resources/terminfo"
cp LICENSE NOTICE "$APP/Contents/Resources/"
scripts/third-party-licenses.sh "$PWD/$APP/Contents/Resources/ThirdPartyLicenses"
# Icon Composer の .icon は actool で Assets.car(macOS 26 以降の Liquid Glass 用)と、
# CFBundleIconFile で引かれる旧来の AppIcon.icns の両方に焼く
ICON_TMP=$(mktemp -d)
trap 'rm -rf "$ICON_TMP"' EXIT
xcrun actool Sources/hui/AppIcon.icon \
  --compile "$APP/Contents/Resources" \
  --app-icon AppIcon \
  --output-partial-info-plist "$ICON_TMP/partial.plist" \
  --platform macosx --target-device mac --minimum-deployment-target 27.0 \
  --enable-on-demand-resources NO --development-region en \
  --errors --warnings --output-format human-readable-text
# actool はアイコンを焼けなくても終了コードが 0 のことがあるので、生成物で確かめる
for f in Assets.car AppIcon.icns; do
  if [ ! -f "$APP/Contents/Resources/$f" ]; then
    echo "error: actool did not produce $f" >&2
    exit 1
  fi
done

cp "$APP/Contents/Resources/Assets.car" "$APP/Contents/Resources/AppIcon.icns" "$HELPER/Contents/Resources/"
# LSUIElement: Dock にもアプリ切り替えにも出さない
cat > "$HELPER/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>huid</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID.helper</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>hui Helper</string>
  <key>CFBundleDisplayName</key><string>hui Helper</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>hui</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>hui</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# notarize には Hardened Runtime が必須なので、開発ビルドも同じ条件で署名して差を作らない。
# lldb を当てたいときは com.apple.security.get-task-allow を entitlements に足して署名し直す
#
# 同梱の実行ファイルと入れ子の app は外側の署名に含まれず、個別に、内側から先に署名する。
# huid は launchd から起きて自分が責任プロセスになるので、ペインのシェルの保護リソースの可否は helper の entitlements で決まる
codesign --force --options runtime --entitlements hui.entitlements --sign "$IDENTITY" "$HELPER"
codesign --force --options runtime --sign "$IDENTITY" "$APP/Contents/MacOS/hui-attach" "$APP/Contents/MacOS/huictl"
codesign --force --options runtime --entitlements hui.entitlements --sign "$IDENTITY" "$APP"
echo "built $APP ($VERSION)"
