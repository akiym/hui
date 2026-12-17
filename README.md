# hui

A native macOS terminal workspace for running coding agents side by side. Requires macOS 27 or later on Apple Silicon.

Terminal rendering is done by [libghostty](https://github.com/ghostty-org/ghostty). hui adds the structure of [herdr](https://github.com/herdrdev/herdr) on top of it in Swift: spaces, tabs and panes, a sidebar, agent state detection, and tmux-style prefix keys. Each pane renders to its own Metal layer, so many splits stay fast.

- Sessions survive the app. A small server (`huid`) owns the PTYs, so shells and agents keep running when hui quits, crashes or is rebuilt.
- The sidebar shows every agent and whether it is working, done, or waiting for you. Claude Code, Codex CLI, OpenCode and pi are detected through OSC 7501.
- Notifications, sounds and an optional status LED tell you when an agent needs you or a long command finishes.
- `huictl` lets scripts send notifications and report a pane's state.

## Install

Download `hui-<version>-macos.zip` from [Releases](https://github.com/akiym/hui/releases), unzip it and move `hui.app` to `/Applications`. The build is signed with a Developer ID and notarized.

## Build

You need macOS 27, Xcode 27 (Swift 6.4) and zig 0.17 (`brew install zig`).

```sh
git submodule update --init
scripts/build-ghostty.sh
scripts/build-ghostty-vt.sh
scripts/bundle.sh
open build/hui.app
```

## Usage

The prefix key is `ctrl+t`. Some of the default keys:

| Key | Action |
|---|---|
| `prefix` `c` | New tab |
| `prefix` `%` / `prefix` `"` | Split vertically / horizontally |
| `prefix` `h` `j` `k` `l` | Move focus between panes |
| `prefix` `z` | Zoom the pane |
| `prefix` `[` | Copy mode (vi keys) |
| `prefix` `w` | Notify when the running command finishes |
| `cmd+e` / `cmd+shift+e` | Switch space or agent / agents only |

hui reads `~/.config/hui/config.toml` and starts with the defaults when the file is missing. Terminal settings such as fonts and colors come from your Ghostty configuration.

## Documentation

The documentation is written in Japanese.

- [Configuration](docs/configuration.md): keys, custom commands, sounds, notifications, SidePulse, agent detection, shell
- [huictl](docs/huictl.md): notifications and pane state from scripts
- [Sessions](docs/sessions.md): how `huid` keeps sessions alive, and its trust boundary
- [Development](docs/development.md): development builds, signing, tests, CI, releases

## License

Apache-2.0. hui includes code ported from other projects; see [NOTICE](NOTICE). `hui.app` bundles the license texts of the third-party works it ships under `Contents/Resources/ThirdPartyLicenses/`.
