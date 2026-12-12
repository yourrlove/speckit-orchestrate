# Orchestrate extension

Implements a spec-kit feature's `tasks.md` with a generator/verifier pipeline instead of
`/speckit-implement`:

```
Orchestrator (Claude)  ── tasks.md → task briefs + dependency graph
   ├─ brief 1 → Generator (OpenCode) ⇄ Verifier (Claude)  ─┐
   ├─ brief 2 → Generator (OpenCode) ⇄ Verifier (Claude)  ─┼─ merge → integ/<feature>
   └─ brief 3 → Generator (OpenCode) ⇄ Verifier (Claude)  ─┘        → final review (Claude)
```

Command: `speckit.orchestrate.run` (`/speckit-orchestrate-run` in Claude Code). It is also
offered as an optional `after_tasks` hook.

## Layout

| Path | Purpose |
|---|---|
| `commands/speckit.orchestrate.run.md` | orchestrator instructions |
| `scripts/run.py` | dependency scheduler, merges into `integ/<feature>`, ticks tasks.md |
| `scripts/loop.sh` | one task: generate ⇄ verify, escalation rules |
| `scripts/generate.sh` | one OpenCode round in the task's worktree |
| `scripts/verify.sh` | scope + test gate, then Claude verifier (JSON verdict) |
| `scripts/review.sh` | final review of the integration branch |
| `scripts/status.sh`, `scripts/reset.sh` | status table; rerun a task from scratch |
| `roles/` | prompts, task template, verdict/review schemas |
| `config-template.yml` | models, effort, limits → `orchestrate-config.yml` on install |

Runtime data (git-ignored): `.agents/runs/<id>/`, `.agents/worktrees/`, `.agents/features/`.

## Development

The source lives in `extensions/orchestrate/`; spec-kit runs the installed copy in
`.specify/extensions/orchestrate/`. After editing the source, reinstall:

```bash
specify extension add --dev extensions/orchestrate --force
```

`orchestrate-config.yml` is preserved across reinstalls.

Loop logic can be tested without LLM calls by pointing `GEN_CMD` / `VERIFY_CMD` at fake
scripts (see `scripts/loop.sh`).
