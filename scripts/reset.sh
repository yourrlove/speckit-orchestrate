#!/usr/bin/env bash
# Reset a task so it can run again from round 1 (e.g. after rewriting its brief).
# Removes its worktree, its agent/<id> branch and all run artifacts except task.md.
# A previous run's artifacts are kept under .agents/runs/<id>/history/<timestamp>/.
#
#   reset.sh <task-id>
#
# Refuses if the task is merged (its commits are already on the integration branch),
# or if its loop is running.
set -euo pipefail
ID="${1:?usage: reset.sh <task-id>}"
[[ "$ID" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "bad task id: $ID" >&2; exit 1; }
ROOT="$(git rev-parse --show-toplevel)"
RUN="$ROOT/.agents/runs/$ID"
WT="$ROOT/.agents/worktrees/$ID"
[[ -f "$RUN/task.md" ]] || { echo "missing $RUN/task.md" >&2; exit 1; }
[[ -f "$RUN/merged" ]] && { echo "$ID is merged; write a follow-up task instead" >&2; exit 1; }
exec 9>"$RUN/lock"
flock -n 9 || { echo "loop running for $ID" >&2; exit 1; }

[[ -d "$WT" ]] && git -C "$ROOT" worktree remove --force "$WT"
git -C "$ROOT" rev-parse --verify -q "agent/$ID" >/dev/null && git -C "$ROOT" branch -q -D "agent/$ID"

HIST="$RUN/history/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$HIST"
find "$RUN" -mindepth 1 -maxdepth 1 ! -name task.md ! -name history ! -name lock \
  -exec mv -t "$HIST" {} +
echo "reset $ID (old artifacts in ${HIST#"$ROOT"/})"
