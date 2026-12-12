#!/usr/bin/env bash
# Generator: runs one task round with OpenCode (DeepSeek) inside the task's git worktree.
#
#   generate.sh <task-id> <round>
#
# Inputs  (written by the orchestrator):
#   .agents/runs/<id>/task.md            task brief (goal, scope, acceptance criteria, test cmd)
#   .agents/runs/<id>/feedback-<r-1>.md  verifier feedback from the previous round (round > 1)
# Outputs:
#   .agents/worktrees/<id>               worktree on branch agent/<id>
#   .agents/runs/<id>/gen-<r>.jsonl      raw opencode event stream
#   .agents/runs/<id>/gen-<r>.md         generator's final message
#   .agents/runs/<id>/base               base commit the branch started from
#   one commit per round on agent/<id>   ("agent(<id>): round <r>")
#
# Env (defaults in orchestrate-config.env):
#   GEN_MODEL    model[#variant] for opencode
#   GEN_AGENT    opencode agent (default build); it must be allowed to edit files
#   GEN_TIMEOUT  seconds per round
#   BASE         (default HEAD) ref to branch from, used on round 1 only
#
# Exit: 0 ok · 1 usage/setup error · 2 opencode/provider error · 3 no changes produced
set -euo pipefail

ID="${1:?usage: generate.sh <task-id> <round>}"
ROUND="${2:?usage: generate.sh <task-id> <round>}"
[[ "$ID" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "bad task id: $ID" >&2; exit 1; }

source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
RUN="$ROOT/.agents/runs/$ID"
WT="$ROOT/.agents/worktrees/$ID"
BRANCH="agent/$ID"

[[ -f "$RUN/task.md" ]] || { echo "missing $RUN/task.md" >&2; exit 1; }
apply_overrides "$RUN/task.md"
MODEL="$GEN_MODEL"
# always pass --agent: a project default_agent may deny edits, which --auto cannot override
AGENT="${GEN_AGENT:-build}"   # configs from older installs have no gen_agent
git -C "$ROOT" rev-parse --verify -q HEAD >/dev/null \
  || { echo "repo has no commits; worktrees need a base commit" >&2; exit 1; }

# --- worktree -------------------------------------------------------------
if [[ ! -d "$WT" ]]; then
  BASE_SHA="$(git -C "$ROOT" rev-parse "${BASE:-HEAD}")"
  echo "$BASE_SHA" > "$RUN/base"
  git -C "$ROOT" worktree add -q -b "$BRANCH" "$WT" "$BASE_SHA" 2>/dev/null \
    || git -C "$ROOT" worktree add -q "$WT" "$BRANCH"
fi

# --- session (one opencode session per task, continued across rounds) -----
if [[ ! -f "$RUN/session" ]]; then
  echo "ses_$(echo "$ID" | tr -c 'A-Za-z0-9\n' '_')_$(date +%s)" > "$RUN/session"
fi
SESSION="$(cat "$RUN/session")"

# --- prompt ---------------------------------------------------------------
PROMPT_FILE="$RUN/prompt-$ROUND.md"
{
  if [[ "$ROUND" == 1 ]]; then
    cat "$ROLES/generator.md"
    printf '\n=== TASK ===\n'
    cat "$RUN/task.md"
  else
    PREV=$((ROUND - 1))
    FB="$RUN/feedback-$PREV.md"
    [[ -f "$FB" ]] || { echo "missing $FB" >&2; exit 1; }
    cat "$ROLES/generator-retry.md"
    printf '\n=== VERIFIER FEEDBACK (round %s) ===\n' "$PREV"
    cat "$FB"
  fi
} > "$PROMPT_FILE"

# --- run ------------------------------------------------------------------
OUT="$RUN/gen-$ROUND.jsonl"
set +e
( cd "$WT" && timeout "$GEN_TIMEOUT" opencode run --archived --auto \
    --agent "$AGENT" -m "$MODEL" --session "$SESSION" --title "gen $ID r$ROUND" --format json \
    "$(cat "$PROMPT_FILE")" ) > "$OUT" 2> "$RUN/gen-$ROUND.stderr"
RC=$?
set -e

# final assistant text = text parts of the last message
python3 - "$OUT" > "$RUN/gen-$ROUND.md" <<'PY' || true
import json, sys
texts, last = {}, None
for line in open(sys.argv[1], errors="replace"):
    try: ev = json.loads(line)
    except Exception: continue
    p = ev.get("part") or {}
    if ev.get("type") == "text" and p.get("text"):
        mid = p.get("messageID"); last = mid
        texts.setdefault(mid, []).append(p["text"])
print("\n".join(texts.get(last, [])))
PY

if [[ $RC -ne 0 ]] || grep -q '"type":"error"' "$OUT"; then
  echo "opencode failed (rc=$RC):" >&2
  grep -o '"message":"[^"]*"' "$OUT" | head -3 >&2 || true
  tail -5 "$RUN/gen-$ROUND.stderr" >&2 || true
  exit 2
fi

# --- commit round on the agent branch --------------------------------------
# stage everything except build/test artifacts (scripts/commit-exclude, gitignore syntax)
git -C "$WT" -c core.excludesFile="$SCRIPTS/commit-exclude" add -A
if git -C "$WT" diff --cached --quiet; then
  echo "round $ROUND produced no changes" >&2
  exit 3
fi
git -C "$WT" -c user.name="generator ($MODEL)" -c user.email="generator@agents.local" \
  commit -q -m "agent($ID): round $ROUND"
echo "ok: $BRANCH @ $(git -C "$WT" rev-parse --short HEAD) — report in $RUN/gen-$ROUND.md"
