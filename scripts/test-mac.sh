#!/bin/bash
# Mac で swift build → swift test を回し、全ログと失敗の要約を .mac-test/<run>/ に残す。
# 使い方: scripts/test-mac.sh [swift test の引数...]   例: scripts/test-mac.sh --filter SessionIntegrationTests
# 環境変数: TIMEOUT(秒、既定 900)— swift test がこれを超えたらプロセス一覧とスタックを残して落とす
set -uo pipefail
cd "$(dirname "$0")/.."

timeout=${TIMEOUT:-900}
root=.mac-test
stamp=$(date -u +%Y-%m-%dT%H%M%SZ)
run="$root/$stamp"
mkdir -p "$run"
# 相対リンクにして、作業ツリーを別のパスにマウントした環境からも辿れるようにする
ln -sfn "$stamp" "$root/latest"

started=$(date +%s)
{
  echo "started: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "args: ${*:-<none>}"
  echo "commit: $(git rev-parse --short HEAD 2>/dev/null) $(git log -1 --format=%s 2>/dev/null)"
  echo "dirty:"
  git status --short 2>/dev/null | sed 's/^/  /'
  command -v sw_vers >/dev/null && sw_vers | sed 's/^/  /'
  command -v xcodebuild >/dev/null && xcodebuild -version 2>/dev/null | tr '\n' ' ' | sed 's/^/xcode: /;s/$/\n/'
  swift --version 2>&1 | head -1 | sed 's/^/swift: /'
} > "$run/meta.txt"

# テストが落ちたり止めたりすると、/tmp/hui-* を state にした huid と E2E の launchd ジョブが残り続ける。
# 並行する別の test-mac.sh のものには触らないよう、huid は timeout より長く生きているものだけ、
# ジョブは label の owner pid がもういないものだけを片付ける
stale_test_huids() {
  ps -axo pid=,etime=,command= | awk -v min="$1" '
    function secs(t,   d, x, a, n, i, s) {
      d = 0
      if (index(t, "-")) { split(t, x, "-"); d = x[1]; t = x[2] }
      n = split(t, a, ":"); s = 0
      for (i = 1; i <= n; i++) s = s * 60 + a[i]
      return d * 86400 + s
    }
    $3 ~ /(^|\/)huid$/ && $4 == "--state-dir" && index($5, "/tmp/hui-") == 1 && secs($2) >= min { print $1 }
  '
}
stale=$(stale_test_huids $((timeout + 60)))
if [ -n "$stale" ]; then
  echo "== killing leftover test huid: $(echo $stale)"
  kill $stale 2>/dev/null || true
  sleep 2
  kill -9 $stale 2>/dev/null || true
fi
# huid のペインのジョブ(com.akiym.hui.pane.<stateHash>.<huid の pid>.<nanos>)のうち、持ち主の huid がもういない行を
# launchctl list の形(PID<TAB>Status<TAB>Label)で出す。持ち主が生きているジョブはまだそのペインのものなので触らない
orphan_pane_jobs() {
  launchctl list 2>/dev/null | awk -F'\t' '
    BEGIN { prefix = "com.akiym.hui.pane." }
    index($3, prefix) == 1 { split(substr($3, length(prefix) + 1), p, "."); if (p[2] ~ /^[0-9]+$/) print p[2] "\t" $0 }
  ' | while IFS=$'\t' read -r owner pid status label; do
    kill -0 "$owner" 2>/dev/null && continue
    printf '%s\t%s\t%s\n' "$pid" "$status" "$label"
  done
}
# stub は SIGTERM を無視するので、動いていれば先に SIGKILL してから外す
remove_pane_jobs() {
  while IFS=$'\t' read -r pid status label; do
    [ -n "$label" ] || continue
    echo "== removing orphaned pane job: $label"
    case "$pid" in
      '' | *[!0-9]*) ;;
      *) kill -9 "$pid" 2>/dev/null || true ;;
    esac
    launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
  done
}
if [ "$(uname)" = Darwin ] && command -v launchctl >/dev/null; then
  launchctl list 2>/dev/null | awk -F'\t' 'index($3, "com.akiym.hui.e2e.") == 1 { split(substr($3, 19), p, "."); print p[1], $3 }' |
    while read -r owner label; do
      kill -0 "$owner" 2>/dev/null && continue
      echo "== removing leftover e2e job: $label"
      launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
    done
  orphan_pane_jobs | remove_pane_jobs
fi
echo "leftover test huid killed: ${stale:-none}" | tr '\n' ' ' >> "$run/meta.txt"
echo >> "$run/meta.txt"

# huid がリンクする libghostty-vt。最新なら何もしない
scripts/build-ghostty-vt.sh

# テストも含めて先にビルドし、swift test ではビルドしない(下の署名を swift test のリンクで戻されないため)
echo "== swift build --build-tests (log: $run/build.log)"
swift build --build-tests 2>&1 | tee "$run/build.log"
build_status=${PIPESTATUS[0]}

# e2e が起動する素の hui はリンカの ad-hoc 署名のままで、識別子が hui-<UUID> とビルドごとに変わる。
# Background Task Management はこの識別子で登録元を区別するので、hui が huid を launchd に登録するたびに
# 「"hui" is running in the background」が鳴り、項目も溜まる。固定の識別子で署名し直して同じ項目にする
if [ "$build_status" -eq 0 ] && [ "$(uname)" = Darwin ]; then
  codesign --force --sign - --identifier com.akiym.hui.e2e .build/debug/hui 2>&1 | tee -a "$run/build.log"
  build_status=${PIPESTATUS[0]}
fi

test_status=
if [ "$build_status" -eq 0 ]; then
  echo "== swift test (log: $run/test.log, timeout: ${timeout}s)"
  status_file=$(mktemp)
  wrapper=$(mktemp)
  # 引数をそのまま渡せるよう、実行する 1 行を小さなスクリプトに書いてから疑似端末の下で動かす
  {
    echo '#!/bin/bash'
    # 疑似端末だと色付きと SF Symbols(macOS)になり、report の抜き出しが外れるので両方切る
    printf 'NO_COLOR=1 SWT_SF_SYMBOLS_ENABLED=0 swift test --skip-build --xunit-output %q' "$run/junit.xml"
    for arg in "$@"; do printf ' %q' "$arg"; done
    printf '; echo $? > %q\n' "$status_file"
  } > "$wrapper"
  chmod +x "$wrapper"
  # パイプに書くと swift test の出力がバッファされ、止まったときに最後の数行が出ないまま残る。
  # 疑似端末の下で動かして行ごとに出させる。終了コードはファイルで受け取る(BSD と util-linux で script の引数が違う)。
  # stdin を端末のままにすると script が端末を raw にして、tee の出力が階段状に崩れる
  if [ "$(uname)" = Darwin ]; then
    script -q /dev/null "$wrapper" < /dev/null 2>&1 | perl -pe 'BEGIN { $| = 1 } s/\e\[[0-9;]*[A-Za-z]//g; s/\r$//' | tee "$run/test.log" &
  else
    script -qec "$wrapper" /dev/null < /dev/null 2>&1 | perl -pe 'BEGIN { $| = 1 } s/\e\[[0-9;]*[A-Za-z]//g; s/\r$//' | tee "$run/test.log" &
  fi
  tee_pid=$!

  descendants() {
    local child
    for child in $(pgrep -P "$1" 2>/dev/null || true); do
      echo "$child"
      descendants "$child"
    done
  }

  # launchctl list(PID<TAB>Status<TAB>Label)から、この実行のテストプロセスが作った E2E のジョブの行だけを拾う。
  # label は com.akiym.hui.e2e.<作った pid>.<nanos>。並行する別の test-mac.sh のジョブには触らない
  e2e_jobs() {
    awk -F'\t' -v owners="$1" '
      BEGIN { n = split(owners, a, " "); for (i = 1; i <= n; i++) own[a[i]] = 1; prefix = "com.akiym.hui.e2e." }
      index($3, prefix) == 1 { split(substr($3, length(prefix) + 1), p, "."); if (p[1] in own) print }
    '
  }

  elapsed=0
  while [ ! -s "$status_file" ] && kill -0 "$tee_pid" 2>/dev/null; do
    if [ "$elapsed" -ge "$timeout" ]; then
      echo "error: swift test did not finish in ${timeout}s; dumping processes and stacks to $run/hang/" >&2
      mkdir -p "$run/hang"
      ps -axo pid,ppid,stat,etime,command > "$run/hang/ps.txt"
      # 孤児になった e2e の hui と結合テストのヘルパーも拾う
      mine=$(descendants $$)
      # launchd のジョブの hui は descendants の外(launchd の子)なので、label の owner pid から辿る
      e2e_lines=
      if [ "$(uname)" = Darwin ] && command -v launchctl >/dev/null; then
        e2e_lines=$(launchctl list 2>/dev/null | e2e_jobs "$(echo "$mine" | tr '\n' ' ')")
        printf '%s\n' "$e2e_lines" | grep -v '^$' > "$run/hang/e2e-jobs.txt"
      fi
      e2e_pids=$(printf '%s\n' "$e2e_lines" | awk -F'\t' '$1 ~ /^[0-9]+$/ { print $1 }')
      pids=$(printf '%s\n%s\n%s\n' "$mine" "$e2e_pids" "$(pgrep -f '/\.build/.*/(hui|swiftpm-testing-helper|xctest)( |$)' || true)" | grep -v '^$' | sort -un)
      for pid in $pids; do
        ps -o pid,ppid,stat,etime,command -p "$pid" > "$run/hang/$pid.txt" 2>/dev/null || continue
        # 他プロセスのスタックには task_for_pid の権限が要るので、取れなければ ps だけ残す。
        # CI の runner は sudo がパスワード無しで使えるのでそちらで取る
        if command -v sample >/dev/null; then
          if [ "${GITHUB_ACTIONS:-}" = true ]; then
            sudo -n sample "$pid" 2 -file "$run/hang/$pid.sample.txt" >/dev/null 2>&1
          else
            sample "$pid" 2 -file "$run/hang/$pid.sample.txt" >/dev/null 2>&1
          fi
        fi
        # パイプや socket の相手を待って止まっているときの手掛かり
        lsof -p "$pid" > "$run/hang/$pid.lsof.txt" 2>/dev/null || true
      done
      for pid in $pids; do kill -9 "$pid" 2>/dev/null || true; done
      printf '%s\n' "$e2e_lines" | awk -F'\t' 'NF >= 3 { print $3 }' | while read -r label; do
        launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
      done
      if [ "$(uname)" = Darwin ] && command -v launchctl >/dev/null; then
        # 止めた huid が launchd に回収されて pid が消えるのを待ってから、持ち主のいないジョブを拾う
        sleep 1
        pane_lines=$(orphan_pane_jobs)
        printf '%s\n' "$pane_lines" | grep -v '^$' > "$run/hang/pane-jobs.txt"
        printf '%s\n' "$pane_lines" | remove_pane_jobs
      fi
      echo "timeout" > "$status_file"
      break
    fi
    sleep 2
    elapsed=$((elapsed + 2))
  done
  wait "$tee_pid" 2>/dev/null || true
  test_status=$(cat "$status_file")
  rm -f "$status_file" "$wrapper"
fi

finished=$(date +%s)

# ---- report.txt: agent が最初に読む要約。失敗の箇所だけを抜き出し、全文は build.log / test.log に任せる
report="$run/report.txt"
write_report() {
  if [ "$build_status" -ne 0 ]; then
    overall="BUILD FAILED (exit $build_status)"
  elif [ "$test_status" = timeout ]; then
    overall="TIMEOUT (${timeout}s)"
  elif [ "$test_status" = 0 ]; then
    overall="PASS"
  elif grep -q ': error:' "$run/test.log" && ! grep -q 'Test run with' "$run/test.log"; then
    overall="TEST BUILD FAILED (exit $test_status)"
  else
    overall="TEST FAILED (exit $test_status)"
  fi
  echo "hui test-mac $stamp: $overall ($((finished - started))s)"
  cat "$run/meta.txt"
  echo

  if [ "$build_status" -ne 0 ]; then
    echo "== compile errors (build.log)"
    grep -n -B1 -A3 ': error:' "$run/build.log" | head -200
    echo
    echo "== build.log tail"
    tail -40 "$run/build.log"
    return
  fi

  if grep -q ': error:' "$run/test.log"; then
    echo "== compile errors (test.log)"
    grep -n -B1 -A3 ': error:' "$run/test.log" | head -200
    echo
  fi

  if [ "$test_status" = timeout ]; then
    echo "== hang: processes and stacks are in $run/hang/"
    echo "-- last test lines started but not finished"
    # ◇ started の後に ✔ / ✘ が来ていないテストが止まっている候補
    grep -o '◇ Test .* started' "$run/test.log" | sed 's/◇ Test \(.*\) started/\1/' | grep -v '^run$' | while read -r t; do
      grep -qF -e "✔ Test $t " -e "✘ Test $t " "$run/test.log" || echo "  $t"
    done
    echo
  fi

  if grep -q '✘' "$run/test.log"; then
    echo "== failures"
    # recorded an issue の行と、その直後の ↳ の続き行をまとめて出す
    awk '/✘ Test .* recorded an issue/ {print; keep=1; next} keep && /^↳/ {print; next} {keep=0}' "$run/test.log"
    echo
    grep '✘ Test .* failed after\|✘ Suite \|✘ Test run with' "$run/test.log"
    echo
  fi

  if grep -q 'Fatal error\|Crashed\|\*\*\* Terminating\|Segmentation fault\|Illegal instruction\|Trace/BPT trap' "$run/test.log"; then
    echo "== crash"
    grep -n -A5 'Fatal error\|Crashed\|\*\*\* Terminating\|Segmentation fault\|Illegal instruction\|Trace/BPT trap' "$run/test.log" | head -80
    echo
  fi

  echo "== summary line"
  grep 'Test run with\|Executed .* tests\|Note: Some test targets' "$run/test.log" | grep -v 'Executed 0 tests' || echo "  (none — see test.log tail)"
  echo
  echo "== test.log tail"
  tail -30 "$run/test.log"
}
write_report > "$report"

echo
echo "== report: $report (latest: $root/latest/report.txt)"
head -1 "$report"
if [ "$build_status" -ne 0 ] || [ "$test_status" != 0 ]; then
  exit 1
fi
