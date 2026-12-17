# 開発

ビルドと配布の全体像は [README](../README.md) の「Build」。ここでは開発中に使う手順を書く。
agent 向けの指示(サンドボックスで検証できること、Mac のテスト結果の読み方)は [AGENTS.md](../AGENTS.md)。

## ライセンス本文の同梱

`hui.app` には `LICENSE`・`NOTICE` と、SwiftPM 依存、Ghostty、Ghostty の依存(libghostty に静的リンクされる freetype や libintl、
埋め込みフォント、同梱するシェル統合スクリプトなど)のライセンス本文を `Contents/Resources/ThirdPartyLicenses/` に同梱する
(`scripts/third-party-licenses.sh` が集める)。同梱する Ghostty のシェル統合スクリプト(bash / zsh)は GPL-3.0 で、
ペインのシェルが読み込む別ファイルとして置いている。

Release には、同じ材料から作った SBOM(`hui-<tag>.spdx.json`、SPDX 2.3)も付ける。`scripts/sbom.py` が `Package.resolved`、
Ghostty の submodule、`scripts/build-ghostty.sh` と `scripts/build-ghostty-vt.sh` の生成物から組むので、その 2 つを回した後に
`python3 -I scripts/sbom.py build/hui.spdx.json` で手元でも作れる。ライセンスの識別子は本文から機械的には決められず、
スクリプトの中の表に持っている。Ghostty を上げて依存が増えると表に無い名前で止まるので、表に足す(CI の `swift-macos` も
同じスクリプトを回す)。

## 構成

`HuiCore`(Foundation のみ。Linux でもビルドできる)、`HuiServer`(`hui-attach` / `huictl` と、`hui` アプリが使う中継・クライアント。Linux でもビルドできる)、`HuiDaemon`(`huid` の本体。libghostty-vt をリンクする)、
`hui`(AppKit + libghostty。macOS のみ)に分かれる。

## 開発ビルド

`scripts/dev.sh` は先に `bundle.sh` で `build/hui.app.next` に組み立ててから、起動中の hui を止めて入れ替え、`open` する(hui が落ちている時間は入れ替えのあいだだけ)。ペインのプロセスを持つ `huid` は止めないので、新しい hui がそれに繋ぎ直す。`huid` ごと作り直したいときは `scripts/dev.sh --reset`(ペインのプロセスは全部終わる)。

`scripts/build-ghostty.sh` は GhosttyKit のほかに、同梱するリソース(シェル統合・テーマ・terminfo)と、GhosttyKit に静的リンクされる依存・埋め込みフォント・シェル統合のライセンス本文を `vendor/ghostty-resources/` に置く。`bundle.sh` はこの本文を `Contents/Resources/ThirdPartyLicenses/ghostty-deps/` に入れるので、古いビルドで `licenses/` が無いときは `scripts/build-ghostty.sh --licenses-only` で集め直す(zig のビルドはしない)。

`bundle.sh` は `hui` のほかに `hui-attach`・`huictl` を `Contents/MacOS/` に、`huid` を入れ子の app `Contents/Helpers/hui Helper.app` に同梱し、それぞれ個別に署名する。`huid` を app に包むのは、ペインのプログラムの責任プロセスとして許可ダイアログなどに出るときに、名前(hui Helper)とアイコンが付くようにするため。

版は `Sources/HuiCore/Version.swift` の `Hui.version` が正で、`bundle.sh` はそこから `Info.plist` に書く(tagpr が書き換えるので手では触らない)。
開発ビルドも Hardened Runtime と `hui.entitlements` で署名する(notarize の条件を開発時から揃えるため)。
`CODESIGN_IDENTITY` を指定すると ad-hoc の代わりにその証明書で署名する。lldb を当てるには
`com.apple.security.get-task-allow` を entitlements に足して署名し直す。

ad-hoc 署名は cdhash がビルドごとに変わるので、macOS の TCC(「ファイルとフォルダ」の
「Data shared by 1Password…」など)の許可が `huid` の入れ替えのたびに無効に戻る。普段使いの
ビルドはリリースと同じ Developer ID で署名しておくと許可が残る:

```sh
op run --env-file=gh-infra.env -- scripts/dev.sh
```

`dev.sh` は `ENV_MACOS_CERTIFICATE_P12` / `ENV_MACOS_CERTIFICATE_PASSWORD` があれば release workflow の
macos job と同じ手順で p12 を一時 Keychain に入れて署名し、終わると Keychain の検索リストを元に戻して
一時 Keychain を消す。notarize はしない(`--timestamp` も付けない)。

## テスト

Linux では `HuiCore` と `HuiServer` がビルドでき、`swift test` でそれらのテスト(`HuiServer` は PTY・socket・中継を含む)が回る。

`HuiDaemon`(huid の本体。`Server`・`ServerPane`・`PaneHost` など)は libghostty-vt を静的にリンクするので、`swift build` / `swift test` の前に一度
`scripts/build-ghostty-vt.sh` を回しておく(macOS でも Linux でも要る。zig 0.17.0 と curl と python3 が要る)。
release tarball(`libghostty-vt-1.1.0.tar.gz` と依存の `-deps.tar.gz`)を sha256 で確かめて組み、
`vendor/ghostty-vt/<OS>-<arch>/`(例 `Darwin-arm64`、`Linux-aarch64`。gitignore 済み)に `include/`・`lib/libghostty-vt.a`・`licenses/` を置く。
OS / arch ごとに分かれているので、作業ツリーを Mac と Linux で共有しても互いの `.a` を消さない。`VERSION` の版と OS / arch が同じなら何もしない。
`hui` アプリは `HuiDaemon` に依存しない。vt は GhosttyKit と同じ依存(hwy・simdutf・wuffs など)を持ち、両方をリンクするとシンボルがぶつかるため。
`scripts/test-mac.sh` と `scripts/bundle.sh` は先頭でこのスクリプトを呼ぶ。

macOS では AppKit 層の結合テストと、ビルド済みの `hui` を起動する e2e も走る。e2e は実行ファイルを起動するだけなので先にビルドしておく。結合テストは本物の libghostty でウィンドウ(1200×800)を開くので、テストごとに数秒ウィンドウが出る。e2e は hui を起動するので前面に出てフォーカスを取る。設定は `/tmp` 配下に隔離され、`~/.config/hui` は読まない(Ghostty の設定は読んだ上でテスト用の値で上書きする)。結合テストと e2e は隔離したルートの下に自前の `huid` を立て、終わると止める(普段使いの `huid` には繋がない)。

```sh
swift build && swift test
```

### scripts/test-mac.sh

同じことを回しつつ、全ログと失敗の要約を `.mac-test/<時刻>/`(`latest` が最新。gitignore 済み)に残す。
ビルドは `swift build --build-tests` でテストまで先に済ませ、`swift test --skip-build` で走らせる。その間に
`.build/debug/hui` を固定の識別子 `com.akiym.hui.e2e` で ad-hoc 署名し直す。リンカの署名のままだと識別子が
ビルドごとに変わり、e2e の hui が huid を launchd に登録するたびに macOS が「"hui" is running in the background」を
出す(Background Task Management は登録元を署名識別子で区別する)。`swift build && swift test` を直に回すと
この署名は入らないので、通知が出ても異常ではない。引数は `swift test` にそのまま渡る(`scripts/test-mac.sh --filter SessionIntegrationTests`)。`TIMEOUT`(既定 900 秒)を超えたらプロセス一覧とスタックを `hang/` に落として止める。始める前に、前の実行が残した `/tmp/hui-*` の huid(`TIMEOUT` + 60 秒より長く生きているものだけ。並行する別の実行のものは残す)と、作ったプロセスがもういない E2E の launchd ジョブ、持ち主の huid がもういないペインのジョブ(`com.akiym.hui.pane.*`。stub が動いていれば SIGKILL してから外す)を片付け、止めた huid の pid を `meta.txt` に書く。TIMEOUT のときも同じペインのジョブを片付け、拾った行を `hang/pane-jobs.txt` に残す。

- `report.txt` — 結果(PASS / TEST FAILED / TEST BUILD FAILED / BUILD FAILED / TIMEOUT)、commit と
  dirty なファイル、コンパイルエラー、落ちたテストの `✘ ... recorded an issue at file:line` と `↳` の
  続き行、クラッシュの痕跡、末尾 30 行。たいていこれだけで原因が分かる
- `build.log` / `test.log` — 全文。`junit.xml` — swift-testing の結果
- `hang/` — TIMEOUT のときだけ。`ps.txt`、`e2e-jobs.txt` / `pane-jobs.txt`(片付けた launchd のジョブ)と、各プロセスの `<pid>.txt`(ps)/`<pid>.sample.txt`(スタック)/`<pid>.lsof.txt`(開いている fd)。
  `report.txt` の「started but not finished」に止まっているテスト名が出る
- 同じ症状が前にもあったかは `grep -l '<文言>' .mac-test/*/report.txt`

## format と lint

見た目は `swift format`(ツールチェーン同梱、設定は `.swift-format`)、書き方は SwiftLint(`.swiftlint.yml`)で検査する。
SwiftLint 側は swift-format と重なる見た目のルールを切ってあるので、整形の判断は swift-format に寄せる。
関数や型の長さ・複雑度のルールも切ってあり、そこはレビューで見る。コードを変えたら整形してから両方を通す。
どちらもソースを読むだけなので、`Sources/hui` も Linux で検査できる。

```sh
swift format format --in-place --parallel --recursive Package.swift Sources Tests
swift format lint --strict --parallel --recursive Package.swift Sources Tests
swiftlint lint --strict
```

SwiftLint は CI の `lint` job で版を固定している(`ci.yml` の `SWIFTLINT_VERSION`)。手元も同じ版に揃える。
Mac では `brew install swiftlint`、Linux では Releases の `swiftlint_linux_*.zip` に入っている `swiftlint-static` を使う。
抑止コメント(`// swiftlint:disable:this <rule>`)を使うときは、なぜ避けられないかを隣に書く。

## CI

GitHub Actions(`.github/workflows/ci.yml`)は Linux の `swift:6.4` コンテナで `HuiCore` と `HuiServer` のテストと format・lint(`lint`)、`xcode-27` runner で GhosttyKit のビルド(submodule の commit をキーにキャッシュ)、AppKit 層のビルド・`scripts/test-mac.sh`・`scripts/bundle.sh` を回す。libghostty-vt は両方のジョブで
`scripts/build-ghostty-vt.sh` で組み、zig の版とスクリプトの hash をキーにキャッシュする。Swift は Xcode 27 付属の 6.4 と minor を揃えている。macOS 側が落ちたら `.mac-test/` が artifact `mac-test` に上がる。

`.github/workflows/workflow-audit.yml`(`audit`)は actions の lockfile と zizmor を検査する。zizmor の指摘は main への push のとき code scanning(Security タブ)にも上がる。`swift-linux`・`lint`・`swift-macos`・`audit` の
4 つの job が main の required status checks になっている。

action は `.github/workflows/actions.lock` で固定している。workflow の `uses:` を足したり版を上げたりしたら `gh actions-lock` を回して lockfile を同じコミットに含める。
zizmor 1.32 以降は lockfile を読んで `unpinned-uses` を判定するので、`uses:` はタグ参照のままでよく、`.github/zizmor.yml` は置いていない。

## リポジトリ設定

ruleset・environment・secrets などのリポジトリ設定は `gh-infra.yaml` で管理している。secrets の値は `gh-infra.env` に
1Password の参照で書き、`op run` で `ENV_*` に注入して反映する。`gh-infra.env` は commit しない(gitignore 済み)ので、
手元に次の形で作る。`scripts/dev.sh` を Developer ID で署名するときも同じファイルを使う。

```sh
ENV_MACOS_CERTIFICATE_P12=op://<vault>/<item>/MACOS_CERTIFICATE_P12
ENV_MACOS_CERTIFICATE_PASSWORD=op://<vault>/<item>/MACOS_CERTIFICATE_PASSWORD
ENV_APPLE_ID=op://<vault>/<item>/APPLE_ID
ENV_APPLE_TEAM_ID=op://<vault>/<item>/APPLE_TEAM_ID
ENV_APPLE_APP_SPECIFIC_PASSWORD=op://<vault>/<item>/APPLE_APP_SPECIFIC_PASSWORD
```

```sh
op run --env-file=gh-infra.env -- gh infra plan gh-infra.yaml
op run --env-file=gh-infra.env -- gh infra apply gh-infra.yaml
```

既にある secret は値を変えても上書きされないので、値を変えたときは `apply` に `--force-secrets` を付ける。

## リリース

リリースは tagpr が回す。main に変更が積まれると tagpr が release PR(`Sources/HuiCore/Version.swift` と
`CHANGELOG.md` の更新)を作り、merge すると `.github/workflows/release.yml` がタグを打ち、
タグ vs 版の検査 → draft Release 作成 → `build` job が GhosttyKit と libghostty-vt をビルドして ad-hoc 署名の `hui.app` と SBOM を組む →
`macos` job がそれを受け取って署名・notarize・staple した zip を SBOM と一緒に upload → draft 解除、の順に進む。テストは release PR の CI に任せ、
release workflow ではやり直さない。リリースビルドはキャッシュを使わない。

署名鍵と notarize の資格情報に触れるのは `macos` job だけで、この job では第三者の action も zig・SwiftPM のビルドも走らせない
(`scripts/release-mac.sh` に `PREBUILT=1` を渡し、`build` job の成果物に署名するだけにしている)。

- 版は既定で patch が上がる。minor を上げるなら release PR に `tagpr:minor`、major なら `tagpr:major` ラベルを付ける。それ以外の版にするなら release PR の `Version.swift` を書き換える(ラベルより優先される)。
- notarize 失敗などで焼き直すときは release workflow を `workflow_dispatch` で既存のタグを指定して手動実行する(存在しないタグを指定しても checkout で止まるだけ。main に入っていないコミットのタグは verify job が弾く)。
- macos job は environment `release` の secrets を使う。`release` の Deployment branches は `main` に限定している。限定しないと、別ブランチからの `workflow_dispatch` でそのブランチの workflow が environment secrets を使えてしまう。
- `macos` job は environment `release` の Required reviewers(`gh-infra.yaml` の `reviewers`)の承認を待つ。run ページの Review deployments で approve するまで始まらず、`publish` は `macos` に依存するので Release も公開されない。`build` job は承認の前に走るので、ビルドが通ったのを見てから承認できる。
- fork からの PR の workflow は、書き込み権限の無い人のものは毎回承認が要る(`gh-infra.yaml` の `fork_pr_approval: all_external_contributors`)。

### Releases から入れる

`scripts/install-release.sh` は Releases の zip を `gh` で落として `~/Applications/hui.app` に入れる。
引数なしで最新、タグを渡すとその版になる。同じ版が入っていれば何もしないので、入れ直すときは `-f` を付ける。
hui が起動中なら止めてから実行する。
置き換える前に署名と notarize を検証し、入っている版と Team ID が違えば入れない。
初回(または ad-hoc 署名の開発ビルドが入っているとき)は比べる相手が無いので、署名者を表示して確認を求める。
`HUI_TEAM_ID=<Team ID>` を渡すと、確認の代わりにその Team ID と比べる。

```sh
scripts/install-release.sh          # 最新
scripts/install-release.sh v0.1.0   # 版を指定
```

### Secrets

environment `release` に置く secrets。値の反映は「リポジトリ設定」を参照。

| Secret | 内容 |
|---|---|
| `MACOS_CERTIFICATE_P12` | Developer ID Application 証明書 + 秘密鍵の p12 を base64 化したもの |
| `MACOS_CERTIFICATE_PASSWORD` | p12 のパスワード |
| `APPLE_ID` | notarytool 用 Apple ID |
| `APPLE_TEAM_ID` | Team ID |
| `APPLE_APP_SPECIFIC_PASSWORD` | notarytool 用 app-specific password |

p12 は Keychain Access から書き出すか `security export -k login.keychain -t identities -f pkcs12 -o cert.p12`
で作り、`base64 -i cert.p12 | pbcopy` でコピーして 1Password の項目に貼り付ける。

### 手元で焼く

CI の `macos` job が失敗したときなどに、既存のタグを手元の Mac で焼き直すリトライ経路。タグが存在し、
その Release(draft)が既にあることが前提(`release-mac.sh` が `gh release view` で確認する)。
Release がまだ無ければ先に `gh release create vX.Y.Z --title vX.Y.Z --generate-notes --draft` で
draft を作る。作業ツリーは clean(untracked ファイルも含む)で、HEAD がタグにあり、GhosttyKit と libghostty-vt がビルド済みである必要がある。
notarytool の資格情報は一度だけ Keychain に入れる。

```sh
git checkout v0.1.0
scripts/build-ghostty.sh
scripts/build-ghostty-vt.sh

xcrun notarytool store-credentials hui-notary \
  --apple-id you@example.test --team-id TEAMID --password <app-specific-password>

SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=hui-notary \
  scripts/release-mac.sh v0.1.0
gh release edit v0.1.0 --draft=false
```
