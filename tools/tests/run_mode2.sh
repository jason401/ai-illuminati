#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
# The app sets some of these for the Claudes it starts; inherited when a Claude in the app runs this test, the launches
# would no longer add them (or would differ) and claude_cli.golden's env+ lines would fail.
for V in ${(k)parameters[(I)CLAUDE_CODE_*]}; do unset $V; done
ARGS=("$@")
# --affected <changed paths>: only the contract tests, app tests, stage 10 and stage 11 that the paths pick
# (all of them when it says ALL). Guards, builds, the checks outside runTest and the other stages always run.
# Stage 11 (screens) runs when a path is an app file (it compiles them all), AIProjects (the TODO card shows its
# TodoItem) or the screens test itself; affected_tests.py (G7) does not know stage 11, so the choice is made here.
SELECT=0 CONTRACTS=() TESTS=() SPACE_WEB=0 SCREENS=0
if [[ ${1-} == --affected ]]; then
  shift; (( $# )) || { echo "use: zsh tools/tests/run_mode2.sh --affected <paths from the project root>" >&2; exit 2 }
  PICKED=$(zsh tools/affected_tests.sh "$@")
  # Paths as affected_tests.py reads them: real path, relative to the project root (absolute and ./ forms too).
  for P in "$@"; do [[ ${P:A} == "${PWD:A}"/(app/macos/*|app/modules/AIProjects/*|tools/tests/screens_idle.swift) ]] && SCREENS=1; done
  shift $#
  if [[ $PICKED == ALL* ]]; then
    echo "Affected: every test (${PICKED#ALL })"
  else
    SELECT=1
    for KIND NAME in ${=PICKED}; do
      case $KIND in contract) CONTRACTS+=($NAME) ;; test) TESTS+=($NAME) ;; stage) SPACE_WEB=1 ;; *) echo "FAIL: $KIND $NAME" >&2; exit 1 ;; esac
    done
    echo "Affected: contracts ${CONTRACTS[*]:-none}; app tests ${TESTS[*]:-none}; space web $(( SPACE_WEB ? 1 : 0 )); screens $SCREENS"
  fi
fi
# Every swiftc splits its work over all CPUs: without -j it ran few jobs at once (docs/modules-followup.md "O4", "O5-A").
# hw.ncpu counts the efficiency cores too (M3 Pro 11 = 5 P + 6 E); measured as is, so left that way.
J=(-j$(sysctl -n hw.ncpu))
TEST_DIR=$(mktemp -d /tmp/ai-mode2-check.XXXXXX)
LATE_PID=
# Stages 10-12 run beside 8-9 (late_start below); a failed or stopped run stops them first. Ctrl-C and TERM exit
# through the EXIT trap (zsh skips it when a signal kills it).
late_stop() { [[ -n $LATE_PID ]] || return 0; kill -TERM -$LATE_PID 2>/dev/null || true; wait $LATE_PID 2>/dev/null || true; LATE_PID= }
# A failed, timed out or stopped run keeps its evidence outside $TEST_DIR (never in the real data folders): the stage,
# exit code, the last app test started (each shard's), stage 9's output (app-tests.log, or app-tests-<shard>.log) and
# late.log. The newest 10 stay; a passing run keeps nothing.
# The app's Stop (SIGKILL) skips every trap, so it leaves none.
FAIL_ROOT="$HOME/Library/Logs/AI Illuminati/test-failures" FAIL_KEEP=10
save_failure() {
  local rc=$1 dir old
  (( rc )) || return 0
  dir="$FAIL_ROOT/$(date +%Y%m%d-%H%M%S)-$$"
  mkdir -p "$dir" || return 0
  for f in "$TEST_DIR"/(app-tests(|-<->).log|late.log)(N); do cp "$f" "$dir/"; done
  { echo "exit: $rc"
    echo "stage: ${STAGE:-none}"
    [[ -f "$dir/late.log" ]] && echo "late stage: $(grep '^\[1[0-2]/12\]' "$dir/late.log" | tail -1)"
    [[ -f "$dir/app-tests.log" ]] && echo "last app test started: ${$(grep '^▶ ' "$dir/app-tests.log" | tail -1):-none}"
    for f in "$dir"/app-tests-<->.log(Nn); do
      echo "last app test started (shard ${${f:t:r}#app-tests-}): ${$(grep '^▶ ' "$f" | tail -1):-none}"
    done
    [[ -n ${SHARD_FAILED-} ]] && echo "failed shard ${SHARD_FAILED}; alone: $(shard_rerun ${SHARD_FAILED%% *})"
    echo "args: ${ARGS[*]:-}"
    echo "head: $(git rev-parse --short HEAD 2>/dev/null)$( [[ -n $(git status --porcelain 2>/dev/null) ]] && echo ' (changed files)')"
  } > "$dir/summary.txt"
  old=("$FAIL_ROOT"/<->-<->-<->(/On))   # newest first: the names start with the time
  (( ${#old} > FAIL_KEEP )) && rm -rf -- "${old[@]:$FAIL_KEEP}"
  echo "failure log: $dir" >&2
}
# Every run that got past the start, passed or not, adds one line to the run log (tools/tests/run_log.py: its stage and
# part times, each app test's time and result, the machine's load at the start and the end), so slow, growing and
# flaky tests can be read back later: python3 tools/tests/run_log.py. Never changes the run's exit code.
run_record() {
  [[ -n ${RUN_T0-} ]] || return 0
  PYTHONDONTWRITEBYTECODE=1 python3 tools/tests/run_log.py record "$TEST_DIR" --rc $1 --secs $(secs $RUN_T0) \
    --stage="${STAGE-}" --stage-secs "${STAGE_T0:+$(secs $STAGE_T0)}" --args="${ARGS[*]:-}" --select ${SELECT:-0} \
    --jobs "${TEST_JOBS-}" --failed-shard "${${SHARD_FAILED-}%% *}" >&2 || true
}
# The real account list must come out of the tests exactly as it went in, so every exit checks it: a pass, a failed
# or timed out stage, Ctrl-C/TERM and --modules. A changed file adds its FAIL; a passing run then fails (exit 1), a
# failing one keeps its own exit code. The app's Stop (SIGKILL) skips the trap, so a stopped run is not checked.
REAL_ACCOUNTS="$HOME/Library/Application Support/AI Illuminati/accounts.json"
real_accounts() { [[ -f "$REAL_ACCOUNTS" ]] && shasum -a 256 "$REAL_ACCOUNTS" || echo missing }
REAL_BEFORE=$(real_accounts)
accounts_check() {
  [[ "$(real_accounts)" != "$REAL_BEFORE" ]] || { (( $1 )) && echo "the real accounts.json is unchanged" >&2 || echo "PASS: the real accounts.json is unchanged"; return 0 }
  echo "FAIL: the real accounts.json changed during the tests" >&2
  (( $1 )) && STAGE="${STAGE:-none}; the real accounts.json changed" || STAGE="the real accounts.json check"
  return 1
}
trap 'RC=$?; late_stop; (( ! ${+functions[contracts_stop]} )) || contracts_stop; (( ! ${+functions[shards_stop]} )) || shards_stop; accounts_check $RC || (( RC )) || RC=1; save_failure $RC; run_record $RC; rm -rf "$TEST_DIR"; exit $RC' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# Compiler module cache (the SDK's clang modules: Foundation, AppKit, SwiftUI, …) kept between runs; homes, data and
# built programs stay in $TEST_DIR. One real path (:A) for every compiler: a moved, copied or differently spelled
# cache (/tmp vs /private/tmp) breaks. Clang locks each module, so several runs at once may share it; clearing it
# does not take clang's locks, so every run holds a shared lock on test-cache.lock for its whole run and clearing
# needs the exclusive one (not waited for: with another run going, the cache stays until a later run).
# AI_ILLUMINATI_TEST_CACHE=fresh: an empty cache inside $TEST_DIR, as before (when the cache is suspected).
if [[ ${AI_ILLUMINATI_TEST_CACHE-} == fresh ]]; then
  CACHE="${TEST_DIR:A}/cache"; echo "test cache: fresh"
else
  CACHE="$HOME/Library/Caches/AI Illuminati/test-cache"
  mkdir -p "$CACHE"; CACHE=${CACHE:A} CACHE_LOCK="${CACHE:h}/test-cache.lock"
  : >> "$CACHE_LOCK"; zmodload zsh/system
  cache_full() { (( $(du -sk "$CACHE" | cut -f1) > 2 * 1024 * 1024 )) }
  if cache_full; then
    if zsystem flock -t 0 -f CACHE_FD "$CACHE_LOCK" 2>/dev/null; then
      # Measured again under the lock: another run may have just cleared it. Moved into $TEST_DIR (same disk) and
      # deleted with it: an AI's rm would put 2 GB in the Trash.
      if cache_full; then mv "$CACHE" "$TEST_DIR/old-cache"; mkdir -p "$CACHE"; echo "test cache over 2 GB: cleared"; fi
      zsystem flock -u $CACHE_FD
    else
      echo "test cache over 2 GB: another test run is using it, kept this time"
    fi
  fi
  # The kept module builds (stage 2) past the newest 3 and the unfinished ones, only while no other run uses them;
  # chosen under the lock (another run may have just pruned them), moved into $TEST_DIR as above.
  ALL_MODULES=("${CACHE:h}/test-modules"/*(N/))
  if (( ${#ALL_MODULES} > 3 )) && zsystem flock -t 0 -f CACHE_FD "$CACHE_LOCK" 2>/dev/null; then
    KEEP_MODULES=("${CACHE:h}/test-modules"/*/.done(Nom[1,3]:h))
    for M in "${CACHE:h}/test-modules"/*(N/); do
      (( ${KEEP_MODULES[(Ie)$M]} )) || { mv "$M" "$TEST_DIR/old-modules-${M:t}" && rm -f "$M.lock"; }
    done
    zsystem flock -u $CACHE_FD
  fi
  zsystem flock -r -f CACHE_FD "$CACHE_LOCK"   # shared, held until this script ends
fi
mkdir -p "$TEST_DIR/data"
cp tools/tests/mode2.swift "$TEST_DIR/main.swift"
# Each stage has a time limit, so a stuck one names itself instead of hanging the run. The stage runs in its own
# process group: on time out (or Ctrl-C) the whole group stops, compiler jobs and test servers included, and
# whatever it left running is stopped when it ends.
limit() {
  local secs=$1; shift
  perl -e '
    my $secs = shift; my $pid = fork // die "fork: $!\n";
    if (!$pid) { setpgrp(0, 0); exec @ARGV or die "exec: $!\n" }
    setpgrp($pid, $pid);
    sub stop { kill "TERM", -$pid; sleep 1; kill "KILL", -$pid; waitpid($pid, 0); exit shift }
    $SIG{ALRM} = sub { stop(142) }; $SIG{INT} = sub { stop(130) }; $SIG{TERM} = sub { stop(143) };
    alarm $secs; waitpid($pid, 0); my $status = $?; alarm 0;
    kill "KILL", -$pid;
    exit($status & 127 ? 128 + ($status & 127) : $status >> 8);
  ' "$secs" "$@" && return 0
  local rc=$?
  (( rc == 142 )) && echo "FAIL: stopped after $secs s: ${1:t}" >&2
  # A failed stage ends the run here: zsh 5.9 skips the EXIT trap (late_stop, rm $TEST_DIR) when set -e stops the
  # script at a function's failure, but runs it on exit.
  exit $rc
}
# A background job (the contracts, stages 10-12) runs under a perl leader in the leader's own process group. The leader
# stops the group (TERM, KILL 2 s later; each limit inside stops its own) when asked (TERM) or when run_mode2 ($1) is
# gone: the app stops a run with SIGKILL, which skips every trap. Then it also kills what the job left in other process
# groups: programs whose command line matches $2 (a pgrep pattern for this run's $TEST_DIR) and their children.
# Only as a background job (`watched … &`): exec makes perl that job, a child of run_mode2 itself.
watched() {
  exec perl -e '
    use POSIX ":sys_wait_h";
    my ($main, $left) = splice @ARGV, 0, 2; setpgrp(0, 0);   # run_mode2 names itself: read later, getppid could already be launchd
    my $pid = fork // die "fork: $!\n";
    if (!$pid) { exec @ARGV or die "exec: $!\n" }
    sub pg { open(my $fh, "-|", "pgrep", @_) or return (); my @p = grep { $_ != $$ } map { 0 + $_ } <$fh>; close $fh; @p }
    sub stop { $SIG{TERM} = "IGNORE"; kill "TERM", -$$; sleep 2; kill "KILL", -$$ }
    $SIG{TERM} = \&stop; $SIG{INT} = "IGNORE";
    while (1) {
      if (waitpid($pid, WNOHANG) == $pid) { exit($? & 127 ? 128 + ($? & 127) : $? >> 8) }
      if (getppid() != $main) {
        $SIG{TERM} = "IGNORE"; kill "TERM", -$$; sleep 2;
        my @all; my @next = pg("-f", "--", $left);
        while (@next) { push @all, @next; @next = map { pg("-P", $_) } @next }
        kill "KILL", @all if @all; kill "KILL", -$$;
      }
      select(undef, undef, undef, 0.2);
    }
  ' "$@"
}
# What this run started: its programs and folders are under $TEST_DIR, spelled /tmp/... or /private/tmp/... (pgrep -f
# reads it as a regex, so the dots are escaped).
LEFT="(${TEST_DIR//./\\.}|${${TEST_DIR:A}//./\\.})/"
# "[n/m] name" before each stage: the app shows it under the current step (project_run). When a stage ends,
# "  [n] name: x.x s" (its parts indented under it), and the whole run's time at the end: where the time goes.
zmodload zsh/datetime
# Each stage and part time also goes to $TEST_DIR/times.tsv for the run log (run_record).
RUN_T0=$EPOCHREALTIME STAGE= STAGE_T0=
secs() { printf '%.1f' $(( EPOCHREALTIME - $1 )) }
stage_end() {
  [[ -n $STAGE ]] || return 0
  local n=${${STAGE#\[}%%/*} name=${STAGE#*\] } s=$(secs $STAGE_T0)
  echo "  [$n] $name: $s s"; printf 'stage\t%s\t%s\t%s\n' $n $name $s >> "$TEST_DIR/times.tsv"; STAGE= STAGE_T0=
}
stage() { stage_end; STAGE=$1 STAGE_T0=$EPOCHREALTIME; echo "$1" }
# The contracts' parts run in their own zsh, without STAGE.
part() {
  local s=$(secs $2)
  echo "    $1: $s s${3:+ $3}"; printf 'part\t%s\t%s\t%s\n' "${${${STAGE-}#\[}%%/*}" $1 $s >> "$TEST_DIR/times.tsv"
}
PYTHONDONTWRITEBYTECODE=1 python3 tools/tests/run_log.py load > "$TEST_DIR/load-start.json" 2>/dev/null || true
stage "[1/12] Module guards and the data folder rule"
# >>> module checks (hashed in tools/module_guard.sha256: changing them needs the user's approval)
limit 60 zsh tools/check_modules.sh fast
PYTHONDONTWRITEBYTECODE=1 limit 60 python3 tools/tests/test_module_dependencies.py
PYTHONDONTWRITEBYTECODE=1 limit 60 python3 tools/tests/test_model_access.py
PYTHONDONTWRITEBYTECODE=1 limit 60 python3 tools/tests/test_own_extensions.py
PYTHONDONTWRITEBYTECODE=1 limit 60 python3 tools/tests/test_parts_discussion.py
# <<< module checks
# The hooks run the same checks before each commit and push; they are installed once by tools/setup_dev.sh.
[[ "$(git config --get core.hooksPath 2>/dev/null)" == .githooks ]] || echo "WARN: git hooks are not installed: zsh tools/setup_dev.sh" >&2
# Only the app picks the real data folder, before it makes anything that reads it.
PYTHONDONTWRITEBYTECODE=1 limit 60 python3 tools/tests/data_folder_rule.py
stage "[2/12] Modules on their own"
# >>> module checks (hashed in tools/module_guard.sha256: changing them needs the user's approval)
# Each built alone (seeing only the modules it names), checked from outside with only its public API; reaching an
# internal name must not compile. -enable-testing only lets the module tests (space_build, space_web) say @testable;
# app files keep a plain import and see public names only.
# Built modules are kept between runs (not with a fresh cache), under a key of what goes into them: every file in
# app/modules, build_modules.sh, its options, the compiler and the SDK. Built in place (the .see links and the slow
# guard need the folder they were built in) under the key's lock; .done marks a whole build, and a failed or stopped
# one is built again. The newest 3 stay (pruned with the cache above, only when no run holds it).
PART_T0=$EPOCHREALTIME MODULE_OPTIONS=(-enable-testing -module-cache-path "$CACHE")
if [[ -n ${CACHE_LOCK-} ]]; then
  MODULE_KEY=$( { xcrun swiftc --version 2>&1; xcrun --show-sdk-path; xcrun --show-sdk-version; print -r -- "${MODULE_OPTIONS[*]}"
    shasum -a 256 tools/build_modules.sh app/modules/**/*(.N) } | shasum -a 256 | cut -c1-16)
  MODULES="${CACHE:h}/test-modules/$MODULE_KEY"
  mkdir -p "${MODULES:h}"; : >> "$MODULES.lock"
  zsystem flock -t 300 -f MODULE_FD "$MODULES.lock"
  if [[ -f "$MODULES/.done" ]]; then
    touch "$MODULES/.done"; MODULE_HOW="(reused $MODULE_KEY)"
  else
    # A run killed outright (the app's Stop) leaves its build going in its own process group (limit); with the key's
    # lock held no live run builds here, so whatever still builds this folder is stopped before it is built again.
    BUILDING="build_modules\\.sh $MODULES( |\$)"
    for P in $(pgrep -f -- "$BUILDING" || true); do kill -KILL -$P 2>/dev/null || kill -KILL $P 2>/dev/null || true; done
    for _ in {1..20}; do pgrep -f -- "$BUILDING" >/dev/null || break; sleep 0.1; done
    rm -rf "$MODULES"
    limit 300 zsh tools/build_modules.sh "$MODULES" $J "${MODULE_OPTIONS[@]}"
    touch "$MODULES/.done"; MODULE_HOW="(built $MODULE_KEY)"
  fi
  zsystem flock -u $MODULE_FD
else
  MODULES="$TEST_DIR/modules" MODULE_HOW="(fresh)"
  limit 300 zsh tools/build_modules.sh "$MODULES" $J "${MODULE_OPTIONS[@]}"
fi
part "build_modules.sh" $PART_T0 "$MODULE_HOW"
# Every module folder's contract test (tools/tests/<name>_contract.swift, AIFoo -> foo): found here, not listed by hand.
# They run at once (O5-B), each with its own home, source, program and limits, up to CONTRACT_JOBS at a time
# (AI_ILLUMINATI_CONTRACT_JOBS, default the CPU count). Each is a fresh zsh under a perl leader (watched: it stops
# the contract when run_mode2 is gone) writing $TEST_DIR/<name>.log, shown in name order when all end; its start and
# end (and every 60 s what still runs) are shown at once. The first failure or time out names its contract and stops
# the others, then the stage fails. Whatever a contract left running (AIRuntime's fake CLIs) is killed when the
# contracts end, passed or not, and when the run stops (EXIT trap).
CONTRACT_JOBS=${AI_ILLUMINATI_CONTRACT_JOBS:-$(sysctl -n hw.ncpu)} PIDS=() NAMES=() T0S=() STARTED=() FAILED=
# 0 or less would wait forever for a free place.
[[ $CONTRACT_JOBS == <1-> ]] || { echo "FAIL: AI_ILLUMINATI_CONTRACT_JOBS must be 1 or more, not '$CONTRACT_JOBS'" >&2; exit 2 }
# Runs in its own zsh -f, so none of the script's traps are there (no EXIT trap deleting $TEST_DIR); TERM ends it.
contract_job() {
  local t0=$EPOCHREALTIME compiled
  limit 300 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -I "$MODULES" -o "$TEST_DIR/$1-contract" "$TEST_DIR/$1-src/main.swift" "$MODULES"/lib*.a
  compiled=$EPOCHREALTIME
  limit 120 env $RUN_ENV "$TEST_DIR/$1-contract"
  part "$2 contract" $t0 "(compile $(printf '%.1f' $(( compiled - t0 ))) s)"
}
# TERM to each job's leader (it stops its group, limits included, within 2 s), then wait for them all. A contract
# leaves what it started in other process groups (AIRuntime's fake CLIs and a `sleep 30` each), passed or stopped,
# so every program of this run's $TEST_DIR still running, and its children, is killed too.
contracts_stop() {
  local p left=() next=()
  for p in $PIDS; do kill -TERM $p 2>/dev/null || true; done
  for p in $PIDS; do wait $p 2>/dev/null || true; done
  PIDS=() NAMES=() T0S=() next=($(pgrep -f -- "$LEFT" || true))
  while (( ${#next} )); do left+=($next); next=($(for p in $next; do pgrep -P $p; done || true)); done
  (( ! ${#left} )) || kill -KILL $left 2>/dev/null || true
}
# A job runs while zsh's own job table says so: a PID taken again by another program after the job ended (kill -0
# would call it alive) is not in it.
zmodload zsh/parameter
running() { [[ -n ${(k)jobstates[(R)*:$1=running*]} ]] }
# Waits until fewer than $1 jobs run; a failed one sets FAILED and stops the rest.
contract_reap() {
  local i rc
  while (( ${#PIDS} >= $1 )); do
    for (( i = ${#PIDS}; i >= 1; i-- )); do
      running ${PIDS[i]} && continue
      wait ${PIDS[i]} && rc=0 || rc=$?
      if (( rc )); then
        FAILED="${NAMES[i]} contract (exit $rc)"; (( rc != 142 )) || FAILED+=" (timed out)"
        echo "    ${NAMES[i]} contract: failed after $(secs ${T0S[i]}) s"
        contracts_stop; return 1
      fi
      echo "    ${NAMES[i]} contract: passed ($(secs ${T0S[i]}) s)"
      PIDS[i]=() NAMES[i]=() T0S[i]=()
    done
    if (( ${#PIDS} >= $1 )); then
      sleep 0.1
      (( EPOCHREALTIME - BEAT < 60 )) || { BEAT=$EPOCHREALTIME; echo "    still running after $(secs $PART_T0) s: ${NAMES[*]}" }
    fi
  done
  return 0
}
PART_T0=$EPOCHREALTIME BEAT=$EPOCHREALTIME
for DIR in app/modules/*(/N); do
  NAME=${(L)${DIR:t}#AI}; SRC=tools/tests/${NAME}_contract.swift
  # --affected: only the picked modules' contracts (the build above, the file checks and S1-S3 below stay).
  if (( SELECT && ! ${CONTRACTS[(Ie)${DIR:t}]} )) && [[ -f $SRC ]]; then echo "skip: ${DIR:t} contract (not affected)"; continue; fi
  [[ -f $SRC ]] || { contracts_stop; echo "FAIL: ${DIR:t} has no contract test $SRC" >&2; exit 1 }
  RUN_ENV=(AI_ILLUMINATI_TEST_HOME="$TEST_DIR/$NAME-home")
  # Projects runs its commands through project_process.py (the app's resources); Chat reads older chats
  # (tools/tests/chat_fixtures) and saves them as the app did before the module.
  grep -q '^// contract needs: app resources' $SRC && RUN_ENV+=(AI_ILLUMINATI_TEST_RESOURCES="$PWD/app/resources")
  grep -q '^// contract needs: chat fixtures' $SRC && RUN_ENV+=(CHAT_FIXTURES="$PWD/tools/tests/chat_fixtures")
  mkdir -p "$TEST_DIR/$NAME-src" "$TEST_DIR/$NAME-home"
  cp $SRC "$TEST_DIR/$NAME-src/main.swift"
  contract_reap $CONTRACT_JOBS || break
  watched $$ "$LEFT" zsh -fc "set -eu; zmodload zsh/datetime; $(typeset -p TEST_DIR CACHE MODULES J RUN_ENV)
    $(typeset -f limit secs part contract_job); contract_job $NAME ${DIR:t}" > "$TEST_DIR/$NAME.log" 2>&1 < /dev/null &
  PIDS+=($!) NAMES+=(${DIR:t}) T0S+=($EPOCHREALTIME) STARTED+=($NAME)
  echo "    ${DIR:t} contract: started"
done
[[ -n $FAILED ]] || contract_reap 1 || true
contracts_stop   # passed contracts leave their fake CLIs too
for NAME in $STARTED; do cat "$TEST_DIR/$NAME.log"; done
[[ -z $FAILED ]] || { echo "FAIL: $FAILED" >&2; exit 1 }
(( ! ${#STARTED} )) || part "contracts (${#STARTED}, up to $CONTRACT_JOBS at once)" $PART_T0
# S1 public API snapshots (docs/api), S2 each module's boundary file, S3 App size.
PART_T0=$EPOCHREALTIME
limit 900 zsh tools/check_modules.sh slow "$MODULES" "$TEST_DIR" "$CACHE"
part "S1-S3 (check_modules.sh slow)" $PART_T0
# <<< module checks
[[ ${1-} == --modules ]] && { stage_end; echo "PASS: module stages (1-2) only"; exit 0 }
stage "[3/12] Real data folder check"
mkdir -p "$TEST_DIR/real-home-src" && cp tools/tests/real_home.swift "$TEST_DIR/real-home-src/main.swift"
limit 300 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -I "$MODULES" -o "$TEST_DIR/real-home" "$TEST_DIR/real-home-src/main.swift" "$MODULES/libAIAccounts.a"
limit 60 "$TEST_DIR/real-home"
stage "[4/12] Build WorkspaceDocument"
mkdir -p "$TEST_DIR/resources"
cp app/resources/workspace_mcp.py app/resources/project_process.py app/resources/local_models.json app/resources/mlx_cluster.py app/resources/mlx_stream.py app/resources/searxng_helper.py "$TEST_DIR/resources/"
rsync -a --exclude __pycache__ app/resources/mlx_image "$TEST_DIR/resources/"
rsync -a --exclude __pycache__ app/resources/mlx_eye "$TEST_DIR/resources/"
cp -R app/resources/skills "$TEST_DIR/resources/"
limit 300 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -o "$TEST_DIR/resources/WorkspaceDocument" tools/workspace_document.swift
stage "[5/12] Installer tests"
PYTHONDONTWRITEBYTECODE=1 limit 600 python3 tools/tests/test_install_app.py
stage "[6/12] Workspace MCP tests"
# Each file's time as a part: this stage is the slowest after stage 9 and 2.
PART_T0=$EPOCHREALTIME
PYTHONDONTWRITEBYTECODE=1 limit 600 python3 tools/tests/test_workspace_mcp.py
part "test_workspace_mcp.py" $PART_T0; PART_T0=$EPOCHREALTIME
PYTHONDONTWRITEBYTECODE=1 limit 120 python3 tools/tests/test_mlx_image.py   # the picture engine's parts without MLX, fake engine
part "test_mlx_image.py" $PART_T0; PART_T0=$EPOCHREALTIME
PYTHONDONTWRITEBYTECODE=1 limit 60 python3 tools/tests/test_mlx_eye.py   # Eye of Providence's engine without MLX, fake model
part "test_mlx_eye.py" $PART_T0; PART_T0=$EPOCHREALTIME
PYTHONDONTWRITEBYTECODE=1 limit 120 python3 tools/tests/test_searxng_helper.py   # the SearXNG helper (stage 8), no network
part "test_searxng_helper.py" $PART_T0; PART_T0=$EPOCHREALTIME
PYTHONDONTWRITEBYTECODE=1 limit 60 python3 tools/tests/test_run_log.py   # this script's run log and its report
part "test_run_log.py" $PART_T0; PART_T0=$EPOCHREALTIME
PYTHONDONTWRITEBYTECODE=1 limit 60 python3 tools/tests/test_pre_review.py
part "test_pre_review.py" $PART_T0; PART_T0=$EPOCHREALTIME
PYTHONDONTWRITEBYTECODE=1 limit 60 python3 tools/tests/test_paper_check.py   # the paper project checker (tools/paper), no network
part "test_paper_check.py" $PART_T0; PART_T0=$EPOCHREALTIME
# The local tool loop's terminal command (tools/illuminati_agent) with a fake model; its absolute path finds workspace_mcp.py.
limit 300 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -I "$MODULES" -o "$TEST_DIR/illuminati-agent" "$PWD/tools/illuminati_agent/main.swift" "$MODULES"/lib{AILocalization,AIAccounts,AIModels,AIRuntime,AIWorkspace}.a
ILLUMINATI_AGENT_BIN="$TEST_DIR/illuminati-agent" PYTHONDONTWRITEBYTECODE=1 limit 120 python3 tools/tests/test_illuminati_agent.py
part "illuminati_agent (compile and test_illuminati_agent.py)" $PART_T0
stage "[7/12] Material fixtures"
PYTHONDONTWRITEBYTECODE=1 limit 300 python3 tools/tests/material_fixtures.py "$TEST_DIR/data/material-fixtures"
# Stages 10-12 need only the modules (stage 2), so they run beside 8-9 (about 24 s less; docs/modules-followup.md
# "O4"). One background job in its own process group writes to late.log, shown after stage 9: its stage lines
# reach the app's progress (RunProgress) in order. Keep it all above stage 8's line: affected_tests.py reads stage
# 8's files from the stage 8 marker to the stage 9 marker (both quoted). Its perl leader (watched) stops it when
# run_mode2 asks (late_stop) or is gone.
late_stages() {
  # The cluster suite uses disposable homes, fake peers and dynamically assigned ports.
  # Keep it mandatory even on selective runs. The same watchdog and final wait cover all failures.
  stage "[10/12] MLX cluster and Space web view isolation"
  local cluster_start=$EPOCHREALTIME
  PYTHONDONTWRITEBYTECODE=1 limit 300 python3 tools/tests/test_mlx_cluster.py
  part "test_mlx_cluster.py" $cluster_start
  if (( SELECT && ! SPACE_WEB )); then
    echo "skip: space web view (not affected)"
  else
    mkdir -p "$TEST_DIR/space-web-src" "$TEST_DIR/space-web-home"
    cp tools/tests/space_web.swift "$TEST_DIR/space-web-src/main.swift"
    limit 600 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -I "$MODULES" -o "$TEST_DIR/space-web" "$MODULES"/lib*.a \
        "$TEST_DIR/space-web-src/main.swift"
    limit 300 env AI_ILLUMINATI_TEST_HOME="$TEST_DIR/space-web-home" "$TEST_DIR/space-web"
  fi
  stage "[11/12] Screens stay still"
  if (( SELECT && ! SCREENS )); then
    echo "skip: screens (not affected)"
  else
    mkdir -p "$TEST_DIR/screens-src" "$TEST_DIR/screens-home"
    cp tools/tests/screens_idle.swift "$TEST_DIR/screens-src/screens_idle.swift"
    SCREEN_SOURCES=(${(f)"$(ls app/macos/*.swift | grep -v '^app/macos/main.swift$')"})
    limit 900 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -I "$MODULES" -o "$TEST_DIR/screens" "$MODULES"/lib*.a \
        "${SCREEN_SOURCES[@]}" "$TEST_DIR/screens-src/screens_idle.swift"
    limit 60 env AI_ILLUMINATI_TEST_HOME="$TEST_DIR/screens-home" "$TEST_DIR/screens"
  fi
  stage "[12/12] Icon check"
  limit 300 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -o "$TEST_DIR/icon-check" \
      app/macos/Icon.swift tools/tests/icon_animation.swift
  limit 60 "$TEST_DIR/icon-check"
  limit 300 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -o "$TEST_DIR/usage-panel-check" \
      app/macos/UsagePanelRules.swift tools/tests/usage_panel_rules.swift
  limit 60 "$TEST_DIR/usage-panel-check"
  # The photo viewer's marks and crop: AIChat's PhotoMarkup.swift needs only CoreGraphics, so it compiles alone with its check.
  limit 300 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -o "$TEST_DIR/photo-markup-check" \
      app/modules/AIChat/PhotoMarkup.swift tools/tests/photo_markup.swift
  limit 60 "$TEST_DIR/photo-markup-check"
  # Web Push internals (RFC 8291 vectors, VAPID, endpoint rules): AIRemote's own files with the check, so it sees them
  # (top-level glob only; switch to **/*.swift(N) if AIRemote ever adds subfolders).
  limit 300 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -I "$MODULES" -D WEB_PUSH_INTERNAL -parse-as-library \
      -module-name WebPushCheck -o "$TEST_DIR/web-push-check" app/modules/AIRemote/*.swift tools/tests/web_push.swift "$MODULES/libAILocalization.a"
  limit 60 "$TEST_DIR/web-push-check"
  stage_end
}
# At a lower priority (nice 10): stage 9's timing checks get the CPU first, these compiles take what is left.
late_start() {
  watched $$ "$LEFT" nice -n 10 zsh -fc "set -eu; zmodload zsh/datetime; $(typeset -p TEST_DIR CACHE MODULES SELECT SPACE_WEB SCREENS J)
    $(typeset -f limit secs stage_end stage part late_stages); STAGE= STAGE_T0=; late_stages" \
    > "$TEST_DIR/late.log" 2>&1 < /dev/null &
  LATE_PID=$!
}
late_start
stage "[8/12] Compile app tests"
limit 900 xcrun swiftc -swift-version 5 $J -module-cache-path "$CACHE" -I "$MODULES" -o "$TEST_DIR/run" "$MODULES"/lib*.a \
    app/macos/Login.swift \
    app/macos/Settings.swift app/macos/SettingsWindow.swift app/macos/AssistantApp.swift app/macos/AssistantActivity.swift app/macos/AssistantSettingsWindow.swift app/macos/AssistantRoutinesView.swift app/macos/Permissions.swift app/macos/SkillsWindow.swift app/macos/AISettingsGrid.swift app/macos/TokenStats.swift app/macos/LocalModels.swift app/macos/MLXModels.swift app/macos/ModelsRoles.swift app/macos/ModelsCloud.swift app/macos/ModelsEngines.swift app/macos/ExternalMCPTools.swift app/macos/MendeleyTools.swift app/macos/ToolHub.swift app/macos/ModelHubApp.swift app/macos/RunConditionsApp.swift app/macos/Updater.swift app/macos/ChatLinksApp.swift app/macos/GitBranches.swift app/macos/PhoneAccess.swift app/macos/PhonePermissions.swift tools/tests/space_build.swift tools/tests/phone_access.swift tools/tests/permission_seal.swift tools/tests/phone_perm_page.swift tools/tests/device_sync.swift tools/tests/window_drag.swift tools/tests/project_work.swift tools/tests/ask_ai.swift tools/tests/collab_log.swift tools/tests/meeting_tool.swift tools/tests/sub_rooms.swift tools/tests/todo_work.swift tools/tests/sidebar_show_more.swift tools/tests/coordinator.swift tools/tests/open_rooms.swift tools/tests/project_info.swift tools/tests/update_channel.swift tools/tests/chat_search.swift tools/tests/memory_recall.swift tools/tests/project_memory.swift tools/tests/skill_store.swift tools/tests/search_fixtures.swift tools/tests/run_conditions.swift tools/tests/cli_adapter.swift tools/tests/mac_hands.swift tools/tests/mac_elements.swift tools/tests/models_app.swift tools/tests/model_hub_run.swift tools/tests/model_hub_api.swift tools/tests/runtime_app.swift tools/tests/token_stats.swift tools/tests/chat_links.swift tools/tests/file_links.swift tools/tests/chat_cli.swift tools/tests/failure_recovery.swift tools/tests/tool_hub.swift tools/tests/web_push.swift "$TEST_DIR/main.swift"
stage "[9/12] Run app tests"
# The tests also stop themselves after 120 s without progress (mode2.swift) and name the test.
APP_ENV=(AI_ILLUMINATI_TEST_RESOURCES="$TEST_DIR/resources")
# --affected: the picked runTest names, comma-separated; "-" when none (the checks outside runTest still run).
if (( SELECT )); then ONLY=${(j:,:)TESTS}; APP_ENV+=(AI_ILLUMINATI_TEST_ONLY="${ONLY:--}"); fi
# Shards: AI_ILLUMINATI_TEST_JOBS copies of the test program at once (default the P cores, at most 4: M3 Pro 5, M4 4),
# each with its own copy of the test home ($TEST_DIR/data-<k>: the material fixtures and nothing else yet). Each copy
# runs every check outside runTest (they set up what the tests share) and takes the next runTest no copy has taken
# yet (mode2.swift, AI_ILLUMINATI_TEST_CLAIM), so the slow tests spread out without a table of times. 1: one program
# with $TEST_DIR/data in order, as before (the before/after baseline). docs/modules-followup.md "stage 9 shards".
P_CORES=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu)
TEST_JOBS=${AI_ILLUMINATI_TEST_JOBS:-$(( P_CORES < 4 ? P_CORES : 4 ))}
[[ $TEST_JOBS == <1-> ]] || { echo "FAIL: AI_ILLUMINATI_TEST_JOBS must be 1 or more, not '$TEST_JOBS'" >&2; exit 2 }
# --affected with fewer picked tests than shards: no copy only for the checks outside runTest.
(( ! SELECT || ${#TESTS} >= TEST_JOBS )) || TEST_JOBS=$(( ${#TESTS} ? ${#TESTS} : 1 ))
# Memory short now (macOS pressure warn or worse, or swap grew since the start): 2 shards, said; a count set by hand
# stays. Local models holding much memory are only named (run_log.py shards).
SQUEEZE=(${(f)"$(PYTHONDONTWRITEBYTECODE=1 python3 tools/tests/run_log.py shards $TEST_JOBS "$TEST_DIR/load-start.json" 2>/dev/null)"}) || SQUEEZE=()
if (( ${#SQUEEZE} )); then
  [[ -n ${AI_ILLUMINATI_TEST_JOBS-} || ${SQUEEZE[1]} != <1-> ]] || TEST_JOBS=${SQUEEZE[1]}
  for line in ${SQUEEZE[2,-1]}; do [[ -n ${AI_ILLUMINATI_TEST_JOBS-} && $line == NOTE:* ]] || echo "    $line"; done
fi
# The tests a shard ran (its "▶" lines, in order), as the command that rebuilds and reruns just them in one program
# with a fresh test home ($TEST_DIR is gone by then; the outside checks run as in the shard).
shard_rerun() { local names=(${${(M)${(f)"$(<"$TEST_DIR/app-tests-$1.log")"}:#▶ *}#▶ }); echo "AI_ILLUMINATI_TEST_JOBS=1 AI_ILLUMINATI_TEST_ONLY=${(j:,:)names:--} zsh tools/tests/run_mode2.sh" }
if (( TEST_JOBS == 1 )); then
  # Its output also goes to app-tests.log for the failure log: limit runs in the pipe's subshell, so its exit code is
  # taken from pipestatus (the subshell runs no EXIT trap).
  limit 1500 env $APP_ENV AI_ILLUMINATI_TEST_HOME="$TEST_DIR/data" "$TEST_DIR/run" 2>&1 | tee "$TEST_DIR/app-tests.log"
  APP_RC=${pipestatus[1]}
  (( APP_RC == 0 )) || exit $APP_RC
else
  # Each shard is a fresh zsh under a perl leader (watched: no EXIT trap of this script in it, and it stops when
  # run_mode2 is gone) writing app-tests-<k>.log, shown in shard order when all end; meanwhile each end, and every
  # 60 s the test each shard is in. The first failure or time out stops the others (TERM to their leaders; not the
  # $LEFT sweep of contracts_stop, which would also stop stages 10-12) and fails the stage.
  SHARD_PIDS=() SHARDS_LEFT=() SHARD_FAILED= SHARD_RC=0 PART_T0=$EPOCHREALTIME BEAT=$EPOCHREALTIME
  shards_stop() {
    local p
    for p in $SHARD_PIDS; do kill -TERM $p 2>/dev/null || true; done
    for p in $SHARD_PIDS; do wait $p 2>/dev/null || true; done
    SHARD_PIDS=()
  }
  mkdir "$TEST_DIR/claims"
  for K in {1..$TEST_JOBS}; do
    cp -R "$TEST_DIR/data" "$TEST_DIR/data-$K"
    SHARD_ENV=($APP_ENV AI_ILLUMINATI_TEST_HOME="$TEST_DIR/data-$K" AI_ILLUMINATI_TEST_CLAIM="$TEST_DIR/claims" AI_ILLUMINATI_TEST_SHARD=$K)
    watched $$ "$LEFT" zsh -fc "set -eu; $(typeset -p TEST_DIR SHARD_ENV)
      $(typeset -f limit); limit 1500 env \$SHARD_ENV \"\$TEST_DIR/run\"" > "$TEST_DIR/app-tests-$K.log" 2>&1 < /dev/null &
    SHARD_PIDS+=($!) SHARDS_LEFT+=($K)
  done
  echo "    $TEST_JOBS shards started"
  while (( ${#SHARDS_LEFT} )); do
    for K in $SHARDS_LEFT; do
      running ${SHARD_PIDS[K]} && continue
      wait ${SHARD_PIDS[K]} && SHARD_RC=0 || SHARD_RC=$?
      SHARDS_LEFT=(${SHARDS_LEFT:#$K})
      if (( SHARD_RC )); then
        SHARD_FAILED="$K (exit $SHARD_RC)"; (( SHARD_RC != 142 )) || SHARD_FAILED+=" (timed out)"
        echo "    shard $K: failed after $(secs $PART_T0) s"
        shards_stop; SHARDS_LEFT=(); break
      fi
      echo "    shard $K: passed ($(secs $PART_T0) s, $(grep -c '^▶ ' "$TEST_DIR/app-tests-$K.log") tests)"
    done
    (( ${#SHARDS_LEFT} )) || break
    sleep 0.1
    if (( EPOCHREALTIME - BEAT >= 60 )); then
      BEAT=$EPOCHREALTIME
      NOW=()
      for K in $SHARDS_LEFT; do NOW+=("shard $K ${${$(grep '^▶ ' "$TEST_DIR/app-tests-$K.log" | tail -1)#▶ }:-starting}"); done
      echo "    still running after $(secs $PART_T0) s: ${(j:, :)NOW}"
    fi
  done
  # Every shard repeats the checks outside runTest (all before the first runTest): their lines are shown from shard 1
  # (and a failed shard) only, so the output stays about as long as one program's and the run's end is not cut off.
  for K in {1..$TEST_JOBS}; do
    if (( K == 1 )) || [[ ${SHARD_FAILED%% *} == $K ]]; then
      echo "  shard $K:"; cat "$TEST_DIR/app-tests-$K.log"
    else
      echo "  shard $K (its checks outside runTest as in shard 1):"; awk '/^▶ /{on=1} on || /^PASS: shard /' "$TEST_DIR/app-tests-$K.log"
    fi
  done
  if [[ -n $SHARD_FAILED ]]; then
    echo "FAIL: shard $SHARD_FAILED; alone: $(shard_rerun ${SHARD_FAILED%% *})" >&2
    exit $SHARD_RC
  fi
  part "$TEST_JOBS shards" $PART_T0
fi
stage_end
LATE_T0=$EPOCHREALTIME LATE_RC=0
wait $LATE_PID || LATE_RC=$?
LATE_PID=
cat "$TEST_DIR/late.log"
echo "  [10-12] waited after stage 9: $(secs $LATE_T0) s"
if (( LATE_RC )); then
  STAGE="$(grep '^\[1[0-2]/12\]' "$TEST_DIR/late.log" | tail -1) (stages 10-12 beside 8-9, exit $LATE_RC)"
  echo "FAIL: $STAGE" >&2
  exit 1
fi
stage_end
# What the compiler module cache holds at the end (over 2 GB, the next run clears it).
echo "  test cache: $(du -sh "$CACHE" | cut -f1)"
echo "  total: $(secs $RUN_T0) s"
if (( SELECT )); then echo "PASS: affected tests only; the full test is zsh tools/tests/run_mode2.sh"; fi
