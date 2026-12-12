#!/usr/bin/env bash
# Task status table.
#   status.sh <feature>   tasks of one feature
#   status.sh             every task under .agents/runs
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
RUNS="$ROOT/.agents/runs"
if [[ $# -ge 1 ]]; then
  F="$ROOT/.agents/features/$1/feature.json"
  [[ -f "$F" ]] || { echo "missing $F" >&2; exit 1; }
  mapfile -t IDS < <(jq -r '.tasks[]' "$F")
else
  mapfile -t IDS < <(find "$RUNS" -mindepth 2 -maxdepth 2 -name task.md -printf '%h\n' | xargs -rn1 basename | sort)
fi
printf '%-28s %-19s %-5s %-7s %s\n' TASK STATE ROUND VERDICT REASON
for t in "${IDS[@]}"; do
  S="$RUNS/$t/status"
  if [[ -f "$S" ]]; then
    jq -r --arg t "$t" '[$t, .state, (.round|tostring), (.last_verdict // ""), (.reason // "" | .[0:90])] | @tsv' "$S"
  else
    printf '%s\tpending\t-\t-\t\n' "$t"
  fi
done | awk -F'\t' '{printf "%-28s %-19s %-5s %-7s %s\n", $1, $2, $3, $4, $5}'
