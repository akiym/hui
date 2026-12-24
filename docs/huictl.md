# huictl

`huictl` はスクリプトや手元のシェルから hui に通知やペインの状態を渡すコマンドで、`hui.app` の `Contents/MacOS/` に同梱される。PATH に入れるには symlink を張る。

```
ln -s /Applications/hui.app/Contents/MacOS/huictl ~/.local/bin/huictl
```

`huictl notify` は通知センターに通知を出す。

```
huictl notify "build finished"
huictl notify -t "deploy" -s staging "上がった"
huictl notify -- make test
```

本文は `<ワークスペース> · <タブ>` で、メッセージがあれば改行して続く。クリックするとそのペインにフォーカスが移り、そのペインにフォーカスすると通知は消える。`[sound]` の音が鳴り、`--no-sound` を付けると鳴らない(agent の通知は無音のまま)。`-m -` でメッセージを stdin から読む。

`--` でコマンドを包むと、コマンドが終わったときに通知を出し(`huictl` を動かしたペインのサイドバーには Done の行も残り、失敗は赤、通知と同じく次にそのペインを見ると消える)、終了コードはコマンドのものになる。題名は既定で `make finished` / `make failed (exit 2)`(シグナルで死んだときは `make failed (SIGINT)` のようにシグナル名)、メッセージは既定でコマンドライン全体になる。コマンドが SIGINT・SIGTERM・SIGHUP・SIGPIPE で死んだときは `huictl` も通知を出してから同じシグナルで死ぬので、`for t in a b; do huictl notify -- make $t; done` も ^C で止まる(`$?` は直接動かしたときと同じ 128 + N)。コマンドが起動できないときは通知を出さず、シェルと同じく見つからなければ 127、実行できなければ 126 で終わる。通知を出せなかった(`huid` がいない・古い・拒んだ)ときも stderr に出すだけで、終了コードはコマンドのまま変わらない。

ペインの中で前景から打ったときは、包んだコマンドが走っている間サイドバーの Agents に working として出る(`HUI_PANE` があり、`/dev/tty` を開けて、`huictl` が前景のプロセスグループにいるときだけ。パイプの途中やバックグラウンドでは出ない)。包むコマンドが `claude` などの agent のときは、agent 自身の報告に任せるので `huictl` は出さない。

通知を結び付けるペインは環境変数 `HUI_PANE` で決まる。これは `huid` が各ペインのシェルに入れるので、`huid` を入れ替えた後(`Quit and Kill Sessions`(⌥⌘Q)か `scripts/dev.sh --reset`)に作ったペインから効く。無いと通知はペインに結び付かず、クリックしても hui が前面に出るだけ。古い `huid` には対応しておらず、`huictl notify` は入れ替えを案内して終了コード 1 で終わる。

終了コードは、`notify` が 0 = `huid` が受け取った(hui が繋がっていなくても 0。その旨を stderr に出す)、1 = `huid` がいない・古い・拒んだ、2 = 引数の誤り(`--` で包んだときは上のとおりコマンドの終了コード)。`status` が 1 = 制御端末が無い、2 = 値の誤り。

`huictl status` は OSC 7501 を `/dev/tty` に書いて、ペインの状態を報告する。

```
huictl status blocked --app make -m 'y/n?'
huictl status clear
```

`-m` のメッセージ(と `--title`)は 1 行に限る。OSC 7501 は改行を含む制御文字を許さないので、`-m -` で読んだ stdin も末尾の改行は落とすが、途中に改行があれば値の誤りとして終了コード 2 で終わる。

ペインはサイドバーに `--app` の名前(既定は `script`)の agent として出る。`blocked` にすると Needs you に移り、いつもの通知と音が出る。記録は報告した前面プロセスグループのものなので、スクリプトの中から使えばスクリプトが終わるまで残り、プロンプトから直接打つとプロンプトに戻った時点で消える。

## ワーカーの起動(`huictl spawn`)

`huictl spawn` は、新しい space で agent(ワーカー)を起こしてよいかを hui の画面で尋ね、答えが出るまで待つ。`sbxwrap <agent> --hui` が sandbox の中の agent に代わって呼ぶためのもので、ふだん手で打つことはない。

```
huictl spawn --dir ~/src/web --agent claude --title "ログイン修正" < task.md
```

- 起きるのは `sbxwrap claude --existing [--worktree BRANCH] -- <プロンプト>` だけで、コマンド行は hui が組み立てる。ほかのコマンドや `sbxwrap` のオプションを頼む方法は無い。`--existing` を付けるので、`sbxwrap` の sandbox がまだ無いディレクトリでは起きない(`--worktree` のときだけ、その worktree 用の sandbox を作る)
- 確認は毎回ウィンドウの右上に出て、場所・agent・worktree・プロンプトの全文を見せる。見えない文字は `<U+202E>` の形で出す。答えられるのはクリックだけで、端末への入力は奪わない。hui が後ろにあるときは通知も出す
- ワーカーは頼んだペインの space のすぐ下に、`--title` の名前の space として出る。見ている space は変わらない
- 頼めるのは hui のペインの中(`HUI_PANE`)からだけ。1 つのペインにつき答え待ちは 1 件、動いているワーカーは 3 つまでで、ワーカーからは頼めない。hui が動いていなければその場で断り、溜めない
- `huictl` を止めるか、頼んだペインを閉じると、頼みは取り下げられる
- ワーカーが終わってもペインは残り、最後の出力を読める。キーを押すと閉じる。シェルには戻らない。hui を起動し直した後に終わったワーカーは、ふつうのペインと同じくそのまま閉じる
- `huid` が消えた後の開き直しでは、ワーカーはもう一度走らず、同じディレクトリのふつうのシェルになる

`sbxwrap` はログインシェルの `PATH` から探す(`$SHELL` が zsh・bash・fish のどれでもなければ zsh を使う)。起動できなかった理由はワーカーのペインに出る。

終了コードは 0 = 起こした、3 = 人が断った、2 = 引数の誤り、1 = それ以外の失敗。
