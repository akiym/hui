# hui

個人用の macOS 端末ワークスペース。`HuiCore`(Foundation のみ)・`HuiServer`(中継・クライアント・`hui-attach` / `huictl`)・`HuiDaemon`(`huid` の本体。libghostty-vt をリンクする)と
`hui`(AppKit + libghostty)に分かれる。
ビルド・テスト・CI・リリースの手順は `docs/development.md`。

## この環境で検証できること・できないこと

サンドボックスは Linux。**macOS には一切アクセスできない。**

| 対象 | 検証手段 |
|---|---|
| `Sources/HuiCore`、`Sources/HuiServer`、`Sources/HuiDaemon`、`Tests/HuiCoreTests`、`Tests/HuiServerTests` | `swift test` |
| `Sources/hui`、`Tests/HuiAppTests` | **不可**。`Package.swift` の `#if os(macOS)` でコンパイル対象外。`~/swift/usr/bin/swiftc -parse <file>` で構文だけ確かめ、名前は grep で定義側と突き合わせる |

Linux で `swift test` が通ったことを `Sources/hui` の検証の根拠にしてはいけない。最後は Mac で
`scripts/test-mac.sh`(= `swift build && swift test` + ログ保存)。これはユーザーに依頼する。

## 守ること

- コードを変えたら `swift format` で整形し、`swift format lint --strict` と `swiftlint lint --strict` を通す(コマンドは
  `docs/development.md` の「format と lint」)。どちらも `Sources/hui` を含めて Linux で検査できる
- 版は `Sources/HuiCore/Version.swift` だけに書く(tagpr が書き換える)
- workflow の `uses:` を変えたら `.github/workflows/actions.lock` も同じコミットで更新する。サンドボックスの `gh` は
  401 で `gh actions-lock` が動かないので、`api.github.com` を無認証の curl で引いて SHA / owner_id / repo_id を手で組み、
  CI の workflow-audit に最終確認を任せる
- zizmor 1.32 以降は lockfile を読んで `unpinned-uses` を判定するので `.github/zizmor.yml` は置いていない(`uses:` は
  タグ参照のままでよい)。手元で回すときは `zizmor --no-online-audits .`

## Mac のテスト結果の読み方

**Mac でテストが落ちたと言われたら、ユーザーに貼ってもらう前に `.mac-test/latest/report.txt` を読む。**
作業ツリーは Mac と共有されていて、`scripts/test-mac.sh` の結果がここに入る。たいてい `report.txt` だけで原因が分かる。
各ファイルの中身と `hang/`(TIMEOUT 時)の見方は `docs/development.md` の「scripts/test-mac.sh」。
同じ症状が前にもあったかは `grep -l '<文言>' .mac-test/*/report.txt`。

## サンドボックスの再構築(apt や `~/swift` は作り直すと消える)

Linux(Ubuntu 26.04 aarch64)で HuiCore / HuiServer を `swift test` するための手順。`~/.claude` は残るが、
これ以外は消える。

1. apt: `sudo apt-get install -y libncurses6 libxml2-16 libsqlite3-0 libedit2 libcurl4t64 libpython3-dev`
2. Swift 6.4.1 を `~/swift` に展開する(download.swift.org は許可済み):
   ```sh
   curl -fsSL https://download.swift.org/swift-6.4.1-release/ubuntu2404-aarch64/swift-6.4.1-RELEASE/swift-6.4.1-RELEASE-ubuntu24.04-aarch64.tar.gz | tar xz -C ~
   mv ~/swift-6.4.1-RELEASE-ubuntu24.04-aarch64 ~/swift
   ```
   `ubuntu2604-aarch64` 版も公開されている。そちらなら 3 が不要かもしれないが未確認
3. 24.04 版は libxml2 の soname が合わない(26.04 は `.so.16`、toolchain は `.so.2` を要求)ので symlink を置く:
   `ln -s /usr/lib/aarch64-linux-gnu/libxml2.so.16 ~/swift/usr/lib/swift/linux/libxml2.so.2`
4. zig 0.17.0 を `~/zig` に展開する(ziglang.org は許可済み。xz が無いので python で開く):
   ```sh
   curl -fsSL -o /tmp/zig.tar.xz https://ziglang.org/download/0.17.0/zig-aarch64-linux-0.17.0.tar.xz
   python3 -c "import lzma,tarfile; tarfile.open(fileobj=lzma.open('/tmp/zig.tar.xz')).extractall('/home/agent')"
   mv ~/zig-aarch64-linux-0.17.0 ~/zig
   ```
5. `/etc/sandbox-persistent.sh` に追記する(`/etc` なので消える):
   `export PATH="$HOME/swift/usr/bin:$HOME/zig:$PATH"` と `export SWIFT_BACKTRACE=enable=no`
6. `scripts/build-ghostty-vt.sh` で libghostty-vt を `vendor/ghostty-vt/` に組む(`HuiDaemon` がリンクする。出力は `vendor/ghostty-vt/Linux-aarch64/`)。
   zig 自身の HTTP クライアントは proxy 越しに 400 で失敗するので、スクリプトは tarball を curl で落とし、依存は
   deps tarball を `--system` で渡している。`vendor/` は作業ツリーにあるので作り直しても残る
7. 確認: `swift --version` が `Swift version 6.4.1` を返し、`swift test` が通る
8. SwiftLint を CI と同じ版で入れる(版は `.github/workflows/ci.yml` の `SWIFTLINT_VERSION`。unzip が無いので python で開く):
   ```sh
   curl -fsSL -o /tmp/swiftlint.zip https://github.com/realm/SwiftLint/releases/download/0.65.1/swiftlint_linux_arm64.zip
   python3 -c "import zipfile; zipfile.ZipFile('/tmp/swiftlint.zip').extract('swiftlint-static', '/tmp')"
   sudo install -m 755 /tmp/swiftlint-static /usr/local/bin/swiftlint
   ```
9. 任意: workflow を触るときは actionlint(rhysd/actionlint の linux_arm64)と zizmor(zizmorcore/zizmor の
   aarch64-unknown-linux-gnu)を GitHub releases から落とす
