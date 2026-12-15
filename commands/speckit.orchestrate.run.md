---
description: "Split tasks.md into task briefs and run them through the generator/verifier pipeline (replaces implement)"
---

# Orchestrate Implementation

Implement the feature's `tasks.md` through the generator/verifier pipeline instead of
writing the code yourself. This replaces `__SPECKIT_COMMAND_IMPLEMENT__`; that command
stays available for doing a single escalated task by hand.

Roles:
- **You (orchestrator / planner):** turn tasks into briefs, run the pipeline, unblock
  escalations, integrate. You only write feature code when fixing an escalated task by
  hand is cheaper than another round.
- **Generator** (OpenCode, model in config): implements one brief in its own git worktree.
- **Verifier** (Claude, model in config): checks every round against the brief.
- **Final reviewer** (Claude, model in config): reviews the merged result once.

## User Input

```text
$ARGUMENTS
```

You **MUST** consider the user input before proceeding (if not empty). It may name the
feature, restrict which tasks to run, or point to a plan that is not a spec-kit feature.

## Setup

Pipeline scripts live in `.specify/extensions/orchestrate/scripts/` (call it `$S`):

| Script | What it does |
|---|---|
| `python3 $S/run.py <feature> [--prepare]` | runs all tasks by dependency, merges passing ones into `integ/<feature>`, ticks tasks.md |
| `$S/loop.sh <id>` | one task: generate ⇄ verify up to MAX_ROUNDS (run.py calls it) |
| `$S/review.sh <feature>` | final review of the integration branch |
| `$S/status.sh [feature]` | status table |
| `$S/reset.sh <id>` | wipe a task's worktree/branch/artifacts so it reruns from round 1 |

Models, effort and limits: `.specify/extensions/orchestrate/orchestrate-config.yml`.
Runtime data: briefs `.agents/runs/<id>/task.md`, manifest `.agents/features/<feature>/feature.json`.

## Outline

1. **Locate the feature.** Run `.specify/scripts/bash/check-prerequisites.sh --json --require-tasks --include-tasks`
   from the repo root and parse FEATURE_DIR and AVAILABLE_DOCS (absolute paths). The
   feature name is the basename of FEATURE_DIR (e.g. `001-user-auth`). If the user gave a
   plan outside spec-kit instead, use a short kebab-case feature name and no `tasks_md`.

2. **Check checklists** (if FEATURE_DIR/checklists/ exists). Treat checklists as a
   read-only gate: count `- [ ]` vs `- [x]`/`- [X]` per file and show a table
   (Checklist | Total | Completed | Incomplete | Status). If any is incomplete, STOP and
   ask: "Some checklists have unchecked items. Do you want to proceed anyway? (yes/no)".
   Never modify checklist files.

3. **Load context.** Read tasks.md and plan.md (required), plus spec.md, data-model.md,
   contracts/, research.md and quickstart.md if present. Read the existing code the tasks
   touch. Note the tech stack, test framework and test commands from plan.md.

4. **Write task briefs** — one per unit of work, to `.agents/runs/<feature>-T<NN>/task.md`,
   following `.specify/extensions/orchestrate/roles/task-template.md` exactly.
   Ids are `<feature>-T01`, `<feature>-T02`, … Skip tasks.md items already marked `[X]`.

   The generator is cheap and literal, so the brief carries the quality:
   - **Covers:** list the tasks.md IDs (T001, …) the brief implements. A brief may cover
     several small tasks.md items (e.g. a model and its tests); split items that are too large.
     Every unchecked tasks.md item must be covered by exactly one brief, or reported to the
     user as deliberately left out.
   - **Size:** one coherent change, under an hour for a developer, a handful of files.
   - **Testable criteria only:** each acceptance criterion must be checkable by the test
     command or by reading the diff. If you cannot say how it is checked, rewrite it.
     Watch for wording that admits a literal-but-wrong implementation.
   - **Test command:** one command, exit 0 = pass, scoped to this task's tests so
     parallel tasks do not fail on each other's unfinished work.
   - **Scope globs:** as narrow as possible. Briefs with no dependency path between them
     run in parallel and must have **disjoint** scopes, or they conflict at merge.
     Shared files (registries, configs, package `__init__`, routers) belong to one brief;
     others depend on it.
   - **Context:** spell out the interfaces the task must use or provide (names, signatures,
     paths), especially across dependency edges. Generators never see other briefs.
   - **Depends on:** only real dependencies (tasks.md phases and `[P]` markers are a guide,
     not the rule); every unnecessary edge serializes the run.
   - **Overrides:** `VERIFY_EFFORT=high` for risky briefs (concurrency, security, data
     migrations, parsing untrusted input). Leave everything else at the defaults.

5. **Write the manifest** `.agents/features/<feature>/feature.json`:
   ```json
   { "feature": "<feature>", "base": "<current branch>", "test": "<feature-wide test command>",
     "tasks": ["<feature>-T01", "..."], "tasks_md": "specs/<feature>/tasks.md" }
   ```
   `test` runs after every merge on the integration branch, so it must pass with only
   some briefs merged (use test discovery rather than naming files).

6. **Get approval.** Show the user a table (id, title, covers, depends, scope) and the
   dependency waves, and wait for approval before running anything.

7. **Prepare the integration branch.** Run `python3 $S/run.py <feature> --prepare`; it prints the
   integration worktree path. If the project needs setup no brief should own — ignore
   files for the stack in plan.md (.gitignore, .dockerignore, …: append missing critical
   patterns only, never remove), or a test runner config every brief relies on — make
   those changes **in that worktree** and commit them there:
   `git -C <worktree> -c user.name=orchestrator -c user.email=orchestrator@agents.local commit -am "setup: <what>"`
   (use `git add` first for new files). Every brief then branches from that commit.

8. **Run.** If `gen_backend` is `t3`, first start a Monitor on
   `mkdir -p .agents && touch .agents/events.log && tail -n0 -F .agents/events.log` and handle its
   lines as described under "T3 backend". Run `python3 $S/run.py <feature>` in the background
   and wait for it to finish; do not poll in a loop. Exit 0 = every brief merged, 3 = some blocked. Then run
   `$S/status.sh <feature>`.

9. **Unblock.** For each brief not `merged`, read `.agents/runs/<id>/status`, the last
   `verdict-<r>.json`, `feedback-<r>.md` and the generator's `gen-<r>.md`, then act:

   | State | Usual cause | Action |
   |---|---|---|
   | `task_problem` | brief contradictory or untestable | rewrite the brief, `$S/reset.sh <id>` |
   | `escalated` (stuck / max rounds) | brief unclear, too big, missing context, or generator and verifier disagree | judge who is right; rewrite or split the brief or add context, then `reset.sh`; or fix by hand in `.agents/worktrees/<id>`, commit there, and run `$S/verify.sh <id> <next round>` |
   | `escalated` (no changes) | generator thinks it is done or disagrees | read `gen-<r>.md`; if the verifier was wrong, tell the user and decide together |
   | `merge_conflict` | parallel briefs overlapped | fix scopes or add a dependency, `reset.sh <id>` (it restarts from the current integration branch) |
   | `integration_failed` | brief breaks the feature test once others are merged | read `.agents/runs/<id>/integ.log`, tighten the brief, `reset.sh <id>` |
   | `error` | provider or CLI failure | read the `*.stderr` logs; `reset.sh` and retry, or wait |

   Never edit a verdict to force a pass. Then run `python3 $S/run.py <feature>` again; merged briefs
   are skipped. If a brief is blocked twice for the same reason, stop and ask the user.

### T3 backend (`gen_backend: t3`)

Each brief's generator is a T3 Code thread titled `gen <id>`, visible in the app. It needs
the repo to be a T3 Code project, and you need T3 Code's tools to handle these events:

- `needs_input <id> <thread>`: the generator asked a question. Read it with
  `t3_pending_request` (`list`, then `read`) and `respond` from the brief, spec and plan. If it
  is a product or scope decision they do not settle, ask the user. The run continues by itself.
  If the answer shows the brief was wrong, fix the brief so that a later rerun has it.
- `generated <id> <thread>`: the generator finished a round. Settle that thread right away
  with `t3_thread_organize` (`action: "settle"`, `threadId`); the scripts cannot. A later
  round sends to the same thread, which makes it active again, so settle it again on the next
  `generated`.
- Threads are yours to clean up: the scripts cannot. Once a brief is merged, or after you
  reset it, make sure its `gen <id>` thread is settled. Before reporting, settle
  any that are left (`t3_thread_list` with `titleContains: "gen <feature>"`). Leave the
  threads of unmerged briefs open.
- `attention <id> <thread>`: it timed out or T3 Code became unreachable; the worker may
  still be running. Check it with `t3_thread_read`, stop it with `t3_thread_interrupt`, then
  `reset.sh <id>`.

10. **Final review.** When every brief is merged, run `$S/review.sh <feature>`. On `fix`,
    turn each blocking finding's `suggested_task` into a new brief (next id, `Covers: none`),
    append it to the manifest's `tasks`, run `run.py`, then `review.sh` again (it checks
    the previous review's findings). Report minor findings; do not create briefs for them
    unless the user asks.

11. **Report.** Tell the user:
    - briefs merged, rounds used, escalations and how they were resolved;
    - which tasks.md items were ticked (run.py ticks a brief's `Covers` IDs on merge)
      and any left unchecked, with the reason;
    - the review verdict and its minor findings;
    - Claude cost: sum `total_cost_usd` over `.agents/runs/*/verify-*.raw.json` and
      `.agents/features/<feature>/review-*.raw.json`.

    The result is the branch `integ/<feature>`. **Merging it into the feature branch or
    main is the user's decision** — offer it, never do it unasked. `run.py` already removes
    each merged brief's worktree and keeps its branch. Remove the remaining worktrees,
    including `_integ-<feature>` (`git worktree remove`), only after the user has what
    they need.

## Rules

- Do not dispatch `before_implement` / `after_implement` hooks: the pipeline commits every
  round and every merge itself.
- Do not modify checklist files. Only run.py marks tasks.md items, and only on merge.
- Do not push, open pull requests, or merge into the base branch unless asked.
