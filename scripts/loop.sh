#!/usr/bin/env bash
# Task loop: generate ⇄ verify until pass, or escalate to the orchestrator.
#
#   loop.sh <task-id>
#
# Runs rounds r = next..MAX_ROUNDS:  generate.sh <id> r  →  verify.sh <id> r
# Resumable: picks up after the last round that has a verdict.
#
# Stops when:
#   pass                       → state "passed"     exit 0
#   generator made no changes  → state "escalated"  exit 3  (it may disagree with feedback)
#   same failure as last round → state "escalated"  exit 3  (stuck: same unmet criteria + files)
#   MAX_ROUNDS reached         → state "escalated"  exit 3
#   verifier flags task brief  → state "task_problem" exit 4
#   provider/verifier error twice in a row → state "error" exit 2
#
# State: .agents/runs/<id>/status (JSON), events in .agents/runs/<id>/loop.log
set -euo pipefail

ID="${1:?usage: loop.sh <task-id>}"
[[ "$ID" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "bad task id: $ID" >&2; exit 1; }

source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
RUN="$ROOT/.agents/runs/$ID"
LOG="$RUN/loop.log"
# step commands (overridable for tests of the loop itself)
GEN_CMD="${GEN_CMD:-$SCRIPTS/generate.sh}"
VERIFY_CMD="${VERIFY_CMD:-$SCRIPTS/verify.sh}"
[[ -f "$RUN/task.md" ]] || { echo "missing $RUN/task.md" >&2; exit 1; }
apply_overrides "$RUN/task.md"

# one loop per task at a time
exec 9>"$RUN/lock"
flock -n 9 || { echo "loop already running for $ID" >&2; exit 1; }

log() { printf '%s [%s] %s\n' "$(date -u +%FT%TZ)" "$ID" "$*" | tee -a "$LOG" >&2; }
status() {  # state round reason
  jq -n --arg s "$1" --argjson r "$2" --arg why "$3" --arg t "$(date -u +%FT%TZ)" \
    --arg v "$( [[ -f "$RUN/verdict-$2.json" ]] && jq -r .verdict "$RUN/verdict-$2.json" || echo "")" \
    '{state:$s, round:$r, last_verdict:$v, reason:$why, updated:$t}' > "$RUN/status.tmp"
  # rename is atomic: run.py reads this file while the loop is writing it
  mv "$RUN/status.tmp" "$RUN/status"
}
finish() { status "$1" "$2" "$3"; log "→ $1 (round $2): $3"; exit "$4"; }

# failure signature: stage + unmet criteria + files with blocking issues
signature() {
  jq -c '{stage, unmet:([.criteria[]|select(.met|not)|.id]|sort),
          files:([.blocking[].file]|unique)}' "$RUN/verdict-$1.json"
}

# retry a step once on its "error" exit code
run_step() {  # name error_code cmd...
  local name="$1" errc="$2" rc; shift 2
  for attempt in 1 2; do
    "$@" && rc=0 || rc=$?
    [[ $rc -ne $errc ]] && return $rc
    log "$name error (attempt $attempt, exit $rc)"
  done
  return $rc
}

# --- resume point ---------------------------------------------------------------
R=1
while [[ -f "$RUN/verdict-$R.json" ]]; do R=$((R + 1)); done
if (( R > 1 )); then
  PREV=$((R - 1))
  [[ "$(jq -r .verdict "$RUN/verdict-$PREV.json")" == pass ]] && finish passed "$PREV" "already passed" 0
  log "resuming at round $R"
fi

# --- rounds ---------------------------------------------------------------------
while (( R <= MAX_ROUNDS )); do
  status running "$R" "generating"
  log "round $R: generate ($GEN_MODEL)"
  run_step generate 2 "$GEN_CMD" "$ID" "$R" && GRC=0 || GRC=$?
  case $GRC in
    0) ;;
    3) finish escalated "$R" "generator produced no changes (see gen-$R.md)" 3 ;;
    2) finish error "$R" "generator failed twice (see gen-$R.stderr)" 2 ;;
    4) finish error "$R" "generator thread needs attention (see gen-$R.stderr)" 2 ;;
    *) finish error "$R" "generate.sh exit $GRC" 2 ;;
  esac

  status running "$R" "verifying"
  log "round $R: verify ($VERIFY_MODEL, $VERIFY_EFFORT)"
  run_step verify 2 "$VERIFY_CMD" "$ID" "$R" && VRC=0 || VRC=$?
  case $VRC in
    0) finish passed "$R" "$(jq -r .summary "$RUN/verdict-$R.json")" 0 ;;
    4) finish task_problem "$R" "$(jq -r .task_problem "$RUN/verdict-$R.json")" 4 ;;
    1) [[ -f "$RUN/verdict-$R.json" && -f "$RUN/feedback-$R.md" ]] \
         || finish error "$R" "verify.sh exited 1 without a verdict/feedback (crash?) — see loop.out" 2 ;;
    2) finish error "$R" "verifier failed twice (see verify-$R.stderr)" 2 ;;
    *) finish error "$R" "verify.sh exit $VRC" 2 ;;
  esac

  if (( R > 1 )) && [[ "$(signature "$R")" == "$(signature $((R - 1)))" ]]; then
    finish escalated "$R" "stuck: same failure as round $((R - 1)) — $(jq -r .summary "$RUN/verdict-$R.json")" 3
  fi
  R=$((R + 1))
done
finish escalated "$MAX_ROUNDS" "MAX_ROUNDS reached — $(jq -r .summary "$RUN/verdict-$MAX_ROUNDS.json")" 3
