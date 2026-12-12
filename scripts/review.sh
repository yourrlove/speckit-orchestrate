#!/usr/bin/env bash
# Final review: Claude (REVIEW_MODEL / REVIEW_EFFORT) reviews the whole integration
# branch of a feature after all tasks are merged.
#
#   review.sh <feature>
#
# Inputs:  .agents/features/<feature>/feature.json, task briefs, integ worktree
# Outputs: .agents/features/<feature>/review-<n>.json   (n = 1, 2, ... per call)
#          .agents/features/<feature>/review-<n>.raw.json
# Exit: 0 ship · 1 fix (blocking findings) · 2 setup/reviewer error
set -euo pipefail

FEAT="${1:?usage: review.sh <feature>}"
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
FDIR="$ROOT/.agents/features/$FEAT"
WT="$ROOT/.agents/worktrees/_integ-$FEAT"
[[ -f "$FDIR/feature.json" ]] || { echo "missing $FDIR/feature.json" >&2; exit 2; }
[[ -d "$WT" ]] || { echo "missing integration worktree $WT (run run.py first)" >&2; exit 2; }

N=1; while [[ -f "$FDIR/review-$N.json" ]]; do N=$((N + 1)); done
BASE="$(git -C "$ROOT" merge-base "$(jq -r '.base // "HEAD"' "$FDIR/feature.json")" "integ/$FEAT")"
TEST_CMD="$(jq -r .test "$FDIR/feature.json")"

PROMPT="$(
  cat "$ROLES/reviewer.md"
  printf '\n=== FEATURE MANIFEST ===\n'; cat "$FDIR/feature.json"
  printf '\nbase commit: %s\nfeature test command: %s\n' "$BASE" "$TEST_CMD"
  for t in $(jq -r '.tasks[]' "$FDIR/feature.json"); do
    printf '\n=== TASK BRIEF %s (state: %s) ===\n' "$t" \
      "$(jq -r .state "$ROOT/.agents/runs/$t/status" 2>/dev/null || echo unknown)"
    cat "$ROOT/.agents/runs/$t/task.md"
  done
  if (( N > 1 )); then
    printf '\n=== PREVIOUS REVIEW (round %s) — check whether its findings were fixed ===\n' $((N - 1))
    jq '{verdict, findings, summary}' "$FDIR/review-$((N - 1)).json"
  fi
)"

HEAD_BEFORE="$(git -C "$WT" rev-parse HEAD)"
trap 'git -C "$WT" reset -q --hard "$HEAD_BEFORE"; git -C "$WT" clean -fdxq' EXIT

set +e
( cd "$WT" && claude -p \
    --model "$REVIEW_MODEL" --effort "$REVIEW_EFFORT" \
    --permission-mode default --no-session-persistence \
    --output-format json --json-schema "$(cat "$ROLES/review.schema.json")" \
    --disallowedTools "Edit,Write,NotebookEdit,Agent" \
    --allowedTools "Read,Grep,Glob,Bash" \
    <<<"$PROMPT" ) > "$FDIR/review-$N.raw.json" 2> "$FDIR/review-$N.stderr"
RC=$?
set -e
if [[ $RC -ne 0 ]] || ! jq -e '.is_error==false and (.structured_output|type=="object")' \
      "$FDIR/review-$N.raw.json" >/dev/null 2>&1; then
  echo "reviewer failed (rc=$RC)" >&2; tail -5 "$FDIR/review-$N.stderr" >&2 || true
  rm -f "$FDIR/review-$N.raw.json"
  exit 2
fi
jq '.structured_output
    | if .verdict=="ship" and any(.findings[]; .severity=="blocking") then .verdict="fix" else . end' \
  "$FDIR/review-$N.raw.json" > "$FDIR/review-$N.json"

V="$(jq -r .verdict "$FDIR/review-$N.json")"
echo "$V: $(jq -r .summary "$FDIR/review-$N.json") — $FDIR/review-$N.json ($(jq -r '.total_cost_usd|.*100|round/100' "$FDIR/review-$N.raw.json") USD)"
[[ $V == ship ]] && exit 0 || exit 1
