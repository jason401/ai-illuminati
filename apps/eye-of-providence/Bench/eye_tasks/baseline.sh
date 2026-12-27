#!/bin/zsh
# One model's runs for docs/eye-baseline.md: the smoke tasks first (every kind once), then the full runs.
#   zsh apps/eye-of-providence/Bench/eye_tasks/baseline.sh <label> <results folder> [runs, default 2; 0 = the smoke run only] [model, default <label>]
# Eye may be off (EyeBenchInbox turns it on when a request arrives) and its menu choice is not touched (--model picks
# the step model per task; the inbox must be named to the app via eyeBenchInbox). Each run writes <label>-<n>.json
# and progress.json (how far the run is, run.py --progress) after every task. Run from a chat, keep the inbox and the
# results folder in that chat's folder (not /tmp), so its AI reads them without approval cards. A smoke run that stops or has a runner error ends here (fix that before spending an hour);
# a full run that stops ends the series, since Eye may still be acting (exit 3). Task failures never stop it; runner
# errors in a full run (exit 4) do not either, and are the script's exit code at the end.
set -u
(( $# >= 2 )) || { print -u2 "use: baseline.sh <label> <results folder> [runs] [model]"; exit 2 }
label=$1 out=$2 runs=${3:-2} model=${4:-$label}
inbox=$(defaults read local.aiilluminati.eyeofprovidence eyeBenchInbox 2>/dev/null) || { print -u2 "no eyeBenchInbox named to the app"; exit 2 }
cd "${0:A:h}/../../.." || exit 2
mkdir -p "$out" || exit 2
# caffeinate: no display sleep or screen saver meanwhile (a locked screen is waited out, up to 12 hours: unlocking is
# the user's). The JSON is in --out; stderr keeps the runner's waits and stops.
run() { caffeinate -di python3 -B Bench/eye_tasks/run.py --inbox "$inbox" --model "$model" --unlock-limit 43200 --progress "$out/progress.json" "$@" > /dev/null }

run --smoke --label "$label-smoke" --grace 60 --out "$out/$label-smoke.json"
rc=$?
print "$label-smoke: exit $rc ($out/$label-smoke.json)"
(( rc == 0 )) || exit $rc
files=() worst=0
for (( n = 1; n <= runs; n++ )); do
  run --label "$label" --out "$out/$label-$n.json"
  rc=$?
  print "$label-$n: exit $rc"
  files+=("$out/$label-$n.json")
  (( rc == 3 )) && exit 3
  (( rc > worst )) && worst=$rc   # 4: runner errors in that run (listed by the table, not counted)
done
if (( ${#files} )); then
  python3 -B Bench/eye_tasks/report.py table $files || exit 1
fi
exit $worst
