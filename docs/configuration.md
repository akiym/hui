# 設定

`~/.config/hui/config.toml`。無ければ既定値で起動する(ファイルは生成しない)。再読込はメニューの `Reload Configuration`(⇧⌘,)か Ghostty の `reload_config` keybind で、Ghostty の設定も一緒に読み直す。config.toml にエラーがあるときは内容をアラートで示し、起動時は既定値で、再読込では今の設定のまま続ける。

herdr の config は次の読み替えでほぼそのまま使える。

- `[keys]` / `[[keys.command]]`: そのまま。`[[keys.command]]` のコマンドにはフォーカスペインのディレクトリが環境変数 `HUI_ACTIVE_PANE_CWD` で渡り、herdr 向けのスクリプトのために同じ値が `HERDR_ACTIVE_PANE_CWD` にも入る
- `[ui.sound]` → `[sound]`。`request_path` は `blocked_path` に読み替える(`done_path` はそのまま)
- `[ui]`, `[theme]`, `[update]`, `onboarding` などその他のセクションは無視される

## キー

prefix は `ctrl+t`。`[keys]` で付け替えられる(`action = "prefix+x"` か、prefix なしの `"cmd+e"` のような直接バインド。配列で複数、`switch_tab = "prefix+1..9"` で範囲)。

| アクション | 既定 |
|---|---|
| `new_tab` / `close_tab` | `prefix+c` / `prefix+shift+x` |
| `next_tab` / `previous_tab` | `prefix+n` / `prefix+p` |
| `switch_tab` | `prefix+1..9` |
| `rename_tab` | `prefix+comma` |
| `split_vertical` / `split_horizontal` | `prefix+%` / `prefix+"` |
| `close_pane` | `prefix+x` |
| `focus_pane_left` / `down` / `up` / `right` | `prefix+h` / `j` / `k` / `l` |
| `swap_pane_previous` / `swap_pane_next` | `prefix+{` / `prefix+}` |
| `zoom` | `prefix+z` |
| `new_workspace` / `rename_workspace` / `close_workspace` | `prefix+shift+n` / `prefix+shift+w` / `prefix+shift+d` |
| `previous_agent` / `next_agent` | `prefix+shift+k` / `prefix+shift+j` |
| `copy_mode` | `prefix+[` |
| `notify_when_done` | `prefix+w` |
| `command_palette` / `agent_palette` | `cmd+e` / `cmd+shift+e` |

prefix を 2 回押すと、prefix のキーそのものがペインに届く。

## copy mode とパレット

`prefix+[` で copy mode に入る(tmux の vi 配列)。`hjkl` `0` `$` `C-u` `C-d` `C-b` `C-f` `g` `G` で動き、`Space` / `v` で選択を始め、`Enter` でコピーして抜ける。`q` / `Esc` でもコピーせずに抜ける。入るキーは `copy_mode` というアクションで、`[keys]` で `prefix+[` 以外に付け替えられる(中のキーは固定)。Ghostty の `selection-clear-on-typing` を `false` にしていると、copy mode の出入りで選択が消えない。`/` `?` で検索語(⌘F のバー)を入れて Enter で飛び、`n` `N` で次・前へ移る(端で回り込む)。選択を始めたあとは検索できない。

`command_palette`(space / agent の切り替えパレット)は既定で `cmd+e` の直接バインド。macOS や Ghostty の ⌘E(Use Selection for Find)より先に hui が取るので、Edit メニューの Use Selection for Find にはショートカットが無い。`[[keys.command]]` に `cmd+e` を当てていた設定は重複として弾かれるので `command_palette` か片方を付け替える。パレットは開いた直後は直近に移動した順(Recent)で、一つ前の場所が選ばれているので Return ですぐ戻れる。返事待ち(Needs you)や未読の完了(Done)の agent があればそれが Recent の上に出て先に選ばれるので、通知が来たら ⌘E → Return で飛べる。打って絞り込み、⌃N / ⌃P / ↑ / ↓ で選び、Return で切り替え、Esc で閉じる。copy mode 中の ⌘E は横取りせず Ghostty に届く(選択範囲で検索)。

`agent_palette`(既定で `cmd+shift+e`)は同じパレットを agent だけで開く。並びと選ばれ方は ⌘E と同じで、Recent からは space を除くので、agent のペインにいれば一つ前の agent、いなければ最後にいた agent が選ばれ、⌘⇧E → Return で agent 同士を行き来できる。space 名でも絞り込めるので、打てばその space の agent だけになる。`[keys]` や `[[keys.command]]` で `cmd+shift+e` に何かを当てていた設定は重複として弾かれるので、どちらかを付け替える。

## 音と通知

音は `[sound]` の `path` を鳴らす。`blocked_path`(agent の入力待ち)と `done_path`(agent の完了と `huictl notify` と `notify_when_done` の通知)で場面ごとに別の音にでき、無い場面は `path` に戻る。

agent の入力待ちと完了は、音(`[sound]`)と同じ遷移で、音の設定にかかわらず通知センターにも出る(通知音は無し、クリックでそのペインへ)。そのペインを見ている最中の完了は出ず、見ていないペインの通知はそのペインを見たときに消える。入力待ちの通知は返答すると消える。止めるときは macOS のシステム設定で hui の通知を切る。

## SidePulse

[SidePulse Pro](https://sidepulse.io/pro)(SD スロットの LED)を挿しているなら、`[sidepulse]` で agent の状態を映せる。

```toml
[sidepulse]
enabled = true
# path = "/Volumes/SidePulse"   # 省略すると /Volumes から探す
# brightness = 60               # 1..100
```

agent が入力待ちのあいだは赤く脈打ち、作業を終えてまだ見ていないあいだは青緑に点灯する(サイドバーの状態の色と同じ)。作業中と待機中は消灯のままで、光り出したことで気づける。消えるタイミングは通知と同じで、そのペインを見ると消える。複数の agent がいるときはサイドバーの Priority と同じ順で一番急ぎの状態を出す。hui が `LEDS.LED` を直接書くので、公式の sidepulse ソフトを動かしていると取り合いになる。使うならそちらを止める。初回は macOS がリムーバブルボリュームへのアクセスを確認するので許可する(拒否したら System Settings → Privacy & Security → Files and Folders で hui に許可して `Reload Configuration`)。SD リーダーが 3 分で電源を切る癖は hui が面倒を見る。hui を終了すると消灯する。

## agent の検知

agent は OSC 7501 の報告で検知する。対応は Claude Code(`claude`)、Codex CLI 0.163.0 以降(`codex`)、OpenCode 2.0.29 以降(`opencode`)、pi 1.5.0 以降(`pi`)で、それより古い版や 7501 を話さない agent は検知しない。ラッパー(sbx など)越しに起動しても、stdout が端末なら報告は届くので設定は要らない。claude / codex / opencode / pi 以外の名前で報告する agent も一覧に出る。この仕組みは `huid` が新しいときだけ効くので、hui を更新した後は `Quit and Kill Sessions`(⌥⌘Q)か `scripts/dev.sh --reset` で `huid` を起動し直す(ペインのプロセスは終わる)。

## コマンドの完了通知(notify_when_done)

`notify_when_done`(既定で `prefix+w`)は、フォーカスペインで走っているコマンドが終わったら通知を出すよう指定する。始めてから長いと気づいたビルドなどに後から付けられ、指定中にもう一度押すと取り消す。指定中のコマンドはサイドバーの Agents に working として出て(アイコンは無く、2 行目はペインのタイトル)、取り消すと消え、終わると Done に残る(失敗は赤、2 行目は通知の題名)。そのペインを見ていたときも残り、通知と同じく次にそのペインを見る(フォーカスを移す、hui を前面に戻す)と消える。通知は `huictl notify` と同じもの(本文は `<ワークスペース> · <タブ>`、クリックでそのペインへ、`[sound]` の音)で、題名は押したときの前景プロセスの名前と終了コードから `make finished` / `make failed (exit 2)` / `make stopped`(^Z で止めたとき)のようになる。コマンドの始まりと終わりはシェル統合(OSC 133)で知るので、プロンプトにいるときや、シェル統合の無いペイン(`[shell]` の `integration = "none"` など)では指定できずにビープが鳴る。`ssh` や `sbx run` はそれ自体が一つのコマンドなので指定でき、終わったときに `ssh finished` のように通知される。相手側のシェルが OSC 133 を出さないかぎり中で打ったコマンドの終わりは見えず、出すなら中のコマンドの終わりで通知され、中のプロンプトで押すとビープが鳴る。`[keys]` や `[[keys.command]]` で `prefix+w` に何かを当てていた設定は重複として弾かれるので、どちらかを付け替える。指定は `huid` が持つので hui を再起動しても残る。これも `huid` が新しいときだけ効くので、hui を更新した後は `huid` を起動し直す(古い `huid` のままだと押しても何も起きない)。

## シェル

各ペインのシェルは hui ではなく `huid` が起動する。起動するコマンドとシェル統合は `[shell]` で指定する。

```toml
[shell]
command = ["/bin/bash", "--noprofile", "--norc"]
integration = "detect"
```

- `command`: argv の文字列配列。省略時はログインシェル。PATH は探さないので、先頭は絶対パスで書く(`"zsh"` ではなく `"/bin/zsh"`)。空文字列は書けない
- `integration`: シェル統合の注入先。`detect`(既定。起動するシェルの実行名から選ぶ)/ `none` / `zsh` / `bash` / `fish` / `elvish`

シェルを `huid` が起動するようになったので、Ghostty の設定にある `command` や `shell-integration` は hui のペインには効かない。
