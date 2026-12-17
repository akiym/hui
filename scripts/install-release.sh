#!/bin/sh
# GitHub Releases の macOS 向けビルドを ~/Applications に入れる。
set -eu

app_name=hui
repo=akiym/hui

app_dir="$HOME/Applications"
app="$app_dir/$app_name.app"
pattern="$app_name-*-macos*.zip"

force=
tag=
for arg in "$@"; do
	case "$arg" in
	-f | --force) force=1 ;;
	-*)
		echo "usage: $0 [-f] [tag]" >&2
		exit 2
		;;
	*) tag=$arg ;;
	esac
done

# shellcheck disable=SC2086
tag=$(gh release view $tag --repo "$repo" --json tagName -q .tagName)

if [ -z "$force" ] && [ -d "$app" ]; then
	installed=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
	if [ "v$installed" = "$tag" ]; then
		echo "$app_name $tag is already installed at $app"
		exit 0
	fi
fi

if pgrep -xq "$app_name"; then
	echo "$app_name is running; quit it before replacing $app" >&2
	exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

gh release download "$tag" --repo "$repo" --pattern "$pattern" --dir "$tmp"
# unzip はシンボリックリンクと拡張属性を壊すことがあり、署名と staple が無効になる
# shellcheck disable=SC2086
ditto -x -k "$tmp"/$pattern "$tmp/extracted"

new="$tmp/extracted/$app_name.app"
team_id() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
authority() { codesign -dvv "$1" 2>&1 | sed -n 's/^Authority=//p' | head -1; }

# gh で落とした zip には quarantine が付かず、Gatekeeper は何も検査しない。release の asset が
# 差し替えられていてもそのまま入ってしまうので、置き換える前に自分で確かめる。
codesign --verify --deep --strict "$new"
# Developer ID で署名され notarize 済みであること(ad-hoc や未署名を弾く)
spctl -a -t exec "$new"
# 別の Developer ID で署名し直したものを弾く。Team ID をここに書かずに済むよう、HUI_TEAM_ID か入っている版と比べる
new_team=$(team_id "$new")
expected_team=${HUI_TEAM_ID:-}
expected_from="HUI_TEAM_ID"
if [ -z "$expected_team" ] && [ -d "$app" ]; then
	expected_team=$(team_id "$app")
	expected_from="the installed $app_name"
	# ad-hoc 署名の開発ビルドには Team ID が無く、比べる相手にならない
	if [ "$expected_team" = "not set" ]; then
		expected_team=
	fi
fi
if [ -n "$expected_team" ]; then
	if [ "$expected_team" != "$new_team" ]; then
		echo "error: $tag is signed by team $new_team, but $expected_from says $expected_team" >&2
		exit 1
	fi
else
	# 比べる相手が無い初回は、notarize 済みなら誰の署名でも上の検査を通る。署名者を見せて人に確かめてもらう
	echo "$tag is signed by: $(authority "$new") (team $new_team)"
	if [ ! -r /dev/tty ]; then
		echo "error: nothing to compare the signer with; set HUI_TEAM_ID=$new_team if it is the expected one" >&2
		exit 1
	fi
	printf 'Install it? [y/N] '
	read -r answer </dev/tty
	case "$answer" in
	y | Y) ;;
	*)
		echo "aborted" >&2
		exit 1
		;;
	esac
fi

mkdir -p "$app_dir"
rm -rf "$app"
mv "$new" "$app"
echo "installed $app_name $tag to $app"
