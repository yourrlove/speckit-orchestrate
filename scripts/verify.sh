#!/usr/bin/env bash
# Verifier: checks one generator round for a task.
#
#   verify.sh <task-id> <round>
#
# Stage 1 (mechanical gate, no LLM):
#   - every file changed in <base>..HEAD must match a glob in the task's ```scope block
#   - the task's ```test command must exit 0 in the worktree
#   Either failure writes a synthetic verdict and feedback and skips stage 2.
# Stage 2 (Claude, read-only): reviews the diff against the acceptance criteria and
#   returns JSON matching roles/verdict.schema.json.
#
# Inputs:  .agents/runs/<id>/{task.md,base,gen-<r>.md}, .agents/worktrees/<id>
# Outputs: .agents/runs/<id>/verdict-<r>.json   structured verdict
#          .agents/runs/<id>/feedback-<r>.md    feedback for the generator (on fail)
#          .agents/runs/<id>/gate-<r>.log       test command output
#          .agents/runs/<id>/verify-<r>.raw.json  raw claude -p output (stage 2)
#
# Exit: 0 pass · 1 fail · 2 setup/verifier error · 4 task problem (orchestrator must act)
set -euo pipefail

ID="${1:?usage: verify.sh <task-id> <round>}"
ROUND="${2:?usage: verify.sh <task-id> <round>}"
[[ "$ID" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "bad task id: $ID" >&2; exit 2; }

source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
RUN="$ROOT/.agents/runs/$ID"
WT="$ROOT/.agents/worktrees/$ID"

for f in "$RUN/task.md" "$RUN/base"; do
  [[ -f "$f" ]] || { echo "missing $f" >&2; exit 2; }
done
[[ -d "$WT" ]] || { echo "missing worktree $WT" >&2; exit 2; }
BASE="$(cat "$RUN/base")"
VERDICT="$RUN/verdict-$ROUND.json"
FEEDBACK="$RUN/feedback-$ROUND.md"
GATELOG="$RUN/gate-$ROUND.log"

# --- parse task.md: scope globs, test command, overrides ----------------------
TASKINFO="$(python3 "$LIB/taskinfo.py" "$RUN/task.md")"
TEST_CMD="$(jq -r .test <<<"$TASKINFO")"
[[ -n "$TEST_CMD" ]] || { echo "task.md has no \`\`\`test block" >&2; exit 2; }
[[ "$(jq '.scope|length' <<<"$TASKINFO")" -gt 0 ]] || { echo "task.md has no \`\`\`scope block" >&2; exit 2; }
while IFS='=' read -r k v; do [[ -n "$k" ]] && export "$k=$v"; done \
  < <(jq -r '.overrides|to_entries[]|"\(.key)=\(.value)"' <<<"$TASKINFO")

# write a synthetic fail verdict + feedback (stage 1 failures)
gate_fail() {  # $1 summary, $2 blocking-json-array, $3 exit_code
  local excerpt; excerpt="$(tail -n 40 "$GATELOG" 2>/dev/null || true)"
  jq -n --arg s "$1" --argjson b "$2" --arg cmd "$TEST_CMD" --argjson rc "$3" --arg ex "$excerpt" \
    '{verdict:"fail", tests:{command:$cmd, exit_code:$rc, excerpt:$ex}, criteria:[],
      blocking:$b, nonblocking:[], task_problem:null, summary:$s, stage:"gate"}' > "$VERDICT"
}

# --- snapshot worktree: anything the gate or verifier changes is undone at the end ---
SNAP_HEAD="$(git -C "$WT" rev-parse HEAD)"
SNAP_UNTRACKED="$(git -C "$WT" ls-files --others --exclude-standard | sort)"
restore_worktree() {
  local note=""
  if [[ "$(git -C "$WT" rev-parse HEAD)" != "$SNAP_HEAD" ]] || ! git -C "$WT" diff --quiet HEAD; then
    git -C "$WT" reset -q --hard "$SNAP_HEAD"; note="verifier changed HEAD or tracked files; reverted"
  fi
  comm -13 <(echo "$SNAP_UNTRACKED") <(git -C "$WT" ls-files --others --exclude-standard | sort) \
    | while IFS= read -r f; do [[ -n "$f" ]] && rm -f -- "$WT/$f"; done
  find "$WT/" -mindepth 1 -type d -empty -not -path "$WT/.git*" -delete 2>/dev/null || true
  [[ -n "$note" && -f "$VERDICT" ]] && jq --arg n "$note" '.nonblocking += [$n]' "$VERDICT" > "$VERDICT.tmp" \
    && mv "$VERDICT.tmp" "$VERDICT"
  return 0
}
trap restore_worktree EXIT

# --- stage 1a: scope -----------------------------------------------------------
CHANGED="$(git -C "$WT" diff --name-only "$BASE"..HEAD)"
OUTSIDE="$(python3 - "$TASKINFO" "$CHANGED" <<'PY'
import json, re, sys
globs = json.loads(sys.argv[1])["scope"]
def rx(g):
    out, i = "", 0
    while i < len(g):
        if g.startswith("**/", i): out += "(?:.*/)?"; i += 3
        elif g.startswith("**", i): out += ".*"; i += 2
        elif g[i] == "*": out += "[^/]*"; i += 1
        elif g[i] == "?": out += "[^/]"; i += 1
        else: out += re.escape(g[i]); i += 1
    return re.compile(out + r"\Z")
pats = [rx(g) for g in globs]
for f in sys.argv[2].split("\n"):
    if f and not any(p.match(f) for p in pats):
        print(f)
PY
)"
if [[ -n "$OUTSIDE" ]]; then
  : > "$GATELOG"
  B="$(jq -R -s 'split("\n")|map(select(length>0))|map({file:., line:null,
        issue:"changed outside the task Scope globs",
        fix_hint:"revert this file or move the change into an in-scope file"})' <<<"$OUTSIDE")"
  gate_fail "Scope violation: $(wc -l <<<"$OUTSIDE") file(s) outside Scope." "$B" 0
  STAGE=gate
else
  # --- stage 1b: tests ---------------------------------------------------------
  set +e
  ( cd "$WT" && timeout "$VERIFY_TIMEOUT" bash -c "$TEST_CMD" ) > "$GATELOG" 2>&1
  TRC=$?
  set -e
  if [[ $TRC -ne 0 ]]; then
    B="$(jq -n --arg c "$TEST_CMD" --argjson rc "$TRC" '[{file:"(test command)", line:null,
          issue:("test command exited \($rc)" + (if $rc==124 then " (timeout)" else "" end)),
          fix_hint:("run `\($c)` and fix the failures shown in the excerpt")}]')"
    gate_fail "Test command failed (exit $TRC)." "$B" "$TRC"
    STAGE=gate
  else
    STAGE=llm
  fi
fi

# --- stage 2: Claude review -------------------------------------------------------
if [[ $STAGE == llm ]]; then
  GEN_REPORT="$RUN/gen-$ROUND.md"
  PROMPT="$(
    cat "$ROLES/verifier.md"
    printf '\n=== TASK ===\n'; cat "$RUN/task.md"
    printf '\n=== CONTEXT ===\nbase commit: %s\nround: %s\n' "$BASE" "$ROUND"
    printf 'The harness already ran the test command; it exited 0. Its output tail:\n```\n'
    tail -n 40 "$GATELOG"; printf '```\n'
    printf '\n=== GENERATOR REPORT (claims, unverified) ===\n'
    if [[ -f "$GEN_REPORT" ]]; then cat "$GEN_REPORT"; else echo "(none)"; fi
  )"
  # no edit tools; Bash is open so the verifier can probe behavior. Any change it makes
  # to the worktree is undone by restore_worktree on exit.
  set +e
  ( cd "$WT" && timeout "$VERIFY_TIMEOUT" claude -p \
      --model "$VERIFY_MODEL" --effort "$VERIFY_EFFORT" \
      --permission-mode default --no-session-persistence \
      --output-format json --json-schema "$(cat "$ROLES/verdict.schema.json")" \
      --disallowedTools "Edit,Write,NotebookEdit,Agent" \
      --allowedTools "Read,Grep,Glob,Bash" \
      <<<"$PROMPT" ) > "$RUN/verify-$ROUND.raw.json" 2> "$RUN/verify-$ROUND.stderr"
  VRC=$?
  set -e
  if [[ $VRC -ne 0 ]] || ! jq -e '.is_error==false and (.structured_output|type=="object")' \
        "$RUN/verify-$ROUND.raw.json" >/dev/null 2>&1; then
    echo "verifier failed (rc=$VRC)" >&2
    tail -5 "$RUN/verify-$ROUND.stderr" >&2 || true
    jq -r '.result? // empty' "$RUN/verify-$ROUND.raw.json" 2>/dev/null | tail -5 >&2 || true
    exit 2
  fi
  jq '.structured_output + {stage:"llm"}' "$RUN/verify-$ROUND.raw.json" > "$VERDICT"
  # consistency: a pass with blocking issues or unmet criteria is a fail
  jq 'if .verdict=="pass" and ((.blocking|length)>0 or any(.criteria[]; .met|not))
      then .verdict="fail" else . end' "$VERDICT" > "$VERDICT.tmp" && mv "$VERDICT.tmp" "$VERDICT"
fi

# --- feedback for the generator ------------------------------------------------------
V="$(jq -r .verdict "$VERDICT")"
if [[ $V != pass ]]; then
  jq -r '
    "## Summary\n\(.summary)\n",
    "## Blocking issues (must fix)",
    (.blocking | to_entries[] | "\(.key+1). `\(.value.file)\(if .value.line then ":\(.value.line)" else "" end)` — \(.value.issue)\n   Hint: \(.value.fix_hint)"),
    (if (.criteria|map(select(.met|not))|length)>0 then
       "\n## Unmet acceptance criteria", (.criteria[]|select(.met|not)|"- \(.id): \(.evidence)")
     else empty end),
    (if (.nonblocking|length)>0 then "\n## Non-blocking (optional)", (.nonblocking[]|"- \(.)") else empty end),
    (if .tests.exit_code != 0 then "\n## Test output (tail)\n```\n\(.tests.excerpt)\n```" else empty end)
  ' "$VERDICT" > "$FEEDBACK"
fi

echo "$V ($(jq -r .stage "$VERDICT")): $(jq -r .summary "$VERDICT") — $VERDICT"
if jq -e '.task_problem != null' "$VERDICT" >/dev/null; then exit 4; fi
[[ $V == pass ]] && exit 0 || exit 1
