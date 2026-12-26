<p align="center">
  <img src="assets/card.svg" alt="speckit-orchestrate — Open source · Spec Kit extension" width="100%">
</p>

# speckit-orchestrate

[![Spec Kit](https://img.shields.io/badge/spec--kit-%E2%89%A51.5.0-blue)](https://github.com/github/spec-kit)
[![Version](https://img.shields.io/github/v/tag/yourrlove/speckit-orchestrate?label=version)](https://github.com/yourrlove/speckit-orchestrate/tags)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

A [Spec Kit](https://github.com/github/spec-kit) extension that implements a feature's
`tasks.md` with a multi-agent pipeline instead of `/speckit-implement`: cheap OpenCode
generators write the code, Claude verifiers check every round, and a final Claude review
signs off on the merged result.

```
Orchestrator (Claude)  ── tasks.md → task briefs + dependency graph
   ├─ brief 1 → Generator (OpenCode) ⇄ Verifier (Claude)  ─┐
   ├─ brief 2 → Generator (OpenCode) ⇄ Verifier (Claude)  ─┼─ merge → integ/<feature>
   └─ brief 3 → Generator (OpenCode) ⇄ Verifier (Claude)  ─┘        → final review (Claude)
```

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Usage](#usage)
- [Configuration](#configuration)
- [How it works](#how-it-works)
- [Troubleshooting](#troubleshooting)
- [Development](#development)
- [License](#license)

## Features

- **Task briefs, not raw tasks.** The orchestrator turns `tasks.md` items into
  self-contained briefs with file scope, testable acceptance criteria and a scoped test
  command.
- **Isolated parallel work.** Each brief runs in its own git worktree and branch; briefs
  without a dependency path run in parallel (`max_parallel`).
- **Two-stage verification.** A mechanical gate (scope check, then the test command)
  runs first at no LLM cost; only then does a read-only Claude verifier return a
  schema-checked JSON verdict.
- **Escalation, not endless loops.** A task stops on pass, or escalates when it repeats
  the same failure, hits `max_rounds`, produces no changes, or the brief itself is
  contradictory.
- **Safe integration.** Passing tasks merge into `integ/<feature>`; merge conflicts and
  feature-test failures are detected and the merge is undone. Merged tasks are ticked in
  `tasks.md`.
- **Final review.** One Claude review of the whole integration branch; blocking findings
  become new briefs.
- **Cleans up after itself.** A merged brief's worktree is removed; its branch and run
  artifacts stay.
- **Resumable.** Rerunning skips merged tasks; `reset.sh` restarts a single task.
- **Nothing leaves your machine unasked.** The pipeline never pushes, opens pull
  requests, or merges into your base branch.

## Requirements

| Requirement | Notes |
|---|---|
| [Spec Kit](https://github.com/github/spec-kit) `specify` CLI ≥ 1.5.0 | with the **Claude** integration active |
| [Claude Code](https://claude.com/claude-code) CLI (`claude`), 2.1.354+ for the default models | orchestrator, verifier and final reviewer |
| [OpenCode](https://opencode.ai) CLI (`opencode`) | generator; signed in to the provider used in `gen_model` |
| `git`, `jq`, `python3` | `flock` (util-linux) is also used for task locks |
| A git repository with at least one commit | the pipeline creates worktrees and branches |

Linux and macOS with GNU coreutils are supported; Windows only through WSL.

## Installation

In your project:

```bash
# 1. Extension commands register only for the active integration
specify integration use claude

# 2. Install a tagged release
specify extension add --from https://github.com/yourrlove/speckit-orchestrate/archive/refs/tags/v0.3.2.zip

# 3. Optional: make the `speckit` workflow use the pipeline for its implement step
specify workflow overlay add .specify/extensions/orchestrate/workflows/speckit-orchestrate-overlay.yml
```

`specify` asks you to confirm installs from a URL. To install from a local clone
instead, use `specify extension add --dev <path-to-clone>`.

Check the install:

```bash
specify extension info orchestrate
specify workflow resolve speckit   # with the overlay: implement → orchestrate-implement
```

Add the runtime directories to your project's `.gitignore`:

```gitignore
.agents/runs/
.agents/worktrees/
.agents/features/
```

### Updating

Install the newer tag with `--force`; your `orchestrate-config.yml` is kept:

```bash
specify extension add --from <new-tag-zip-url> --force
```

### Uninstalling

```bash
specify workflow overlay remove speckit orchestrate-implement   # if you added it
specify extension remove orchestrate
```

## Usage

Run the usual Spec Kit flow, then hand the tasks to the pipeline:

```text
/speckit-specify <feature description>
/speckit-plan
/speckit-tasks          → answers "Run these tasks through the generator/verifier pipeline?"
/speckit-orchestrate-run [feature or task filter]
```

The orchestrator then:

1. Checks the feature's checklists (asks before continuing if any item is open).
2. Writes one brief per unit of work to `.agents/runs/<feature>-T<NN>/task.md` and a
   manifest to `.agents/features/<feature>/feature.json`.
3. Shows you the briefs and dependency waves and **waits for your approval**.
4. Runs the pipeline, unblocks escalated tasks, and runs the final review.
5. Reports merged tasks, ticked `tasks.md` items, review findings and Claude cost.

The result is the branch `integ/<feature>`. Merging it into your feature branch or main
is up to you.

### Helper scripts

Located in `.specify/extensions/orchestrate/scripts/` and run from the repository root:

| Command | Purpose |
|---|---|
| `python3 run.py <feature> [--prepare]` | run all briefs by dependency and merge passing ones (`--prepare` only creates the integration branch) |
| `status.sh [feature]` | status table of all briefs |
| `reset.sh <task-id>` | rerun one brief from round 1 (old artifacts move to `history/`) |
| `review.sh <feature>` | final review of `integ/<feature>` |
| `loop.sh <task-id>` | one brief's generate ⇄ verify loop (called by `run.py`) |

## Configuration

Installing creates `.specify/extensions/orchestrate/orchestrate-config.yml`:

| Key | Default | Meaning |
|---|---|---|
| `gen_backend` | `opencode` | `opencode` runs the CLI; `t3` runs each generator as a [T3 Code](https://t3.codes) thread |
| `gen_model` | `opencode-go/deepseek-v4.1-flash#high` | OpenCode model; `#variant` sets reasoning effort |
| `gen_agent` | `build` | OpenCode agent the generator runs as; it must be allowed to edit files (`opencode` backend only) |
| `gen_timeout` | `1800` | seconds per generator round |
| `verify_model` | `claude-sonnet-5-6` | verifier model, every round |
| `verify_effort` | `medium` | verifier effort |
| `verify_timeout` | `900` | seconds per verification, also for test commands |
| `review_model` | `claude-opus-5-6` | final reviewer model |
| `review_effort` | `medium` | final reviewer effort |
| `max_rounds` | `3` | rounds before a brief escalates |
| `max_parallel` | `3` | brief loops running at once |

Precedence, highest first:

1. A brief's `## Overrides` section (`GEN_*`, `VERIFY_*`, `MAX_ROUNDS`), e.g.
   `VERIFY_EFFORT=high` for risky tasks.
2. Environment variables (`GEN_MODEL=... python3 .specify/extensions/orchestrate/scripts/run.py <feature>`).
3. `orchestrate-config.yml`.

### T3 Code backend

With `gen_backend: "t3"`, each brief's generator is a T3 Code thread you can open and watch.
Scripts still run the loop; the verifier and reviewer are unchanged.

- The repo must be a T3 Code project, and `t3` must be on `PATH`.
- Workers run with full access: OpenCode `deny` rules from your project may not apply.
- A worker can ask a question. The brief shows `needs_input` until the orchestrator
  (running inside T3 Code) or you answer it.
- The scripts cannot stop a thread. After a timeout, interrupt it before `reset.sh`.
- Worktrees live under `~/.t3/worktrees/`, linked from `.agents/worktrees/<id>`.
- Threads stay in the sidebar until you archive them.

The orchestrator itself runs in your Claude Code session, so pick its model there
(`/model`).

## How it works

Each brief goes through rounds until it passes or escalates:

1. **Generate** — `generate.sh` runs one OpenCode session in the brief's worktree
   (`.agents/worktrees/<id>`, branch `agent/<id>`) and commits the result. Retries get
   the previous round's feedback.
2. **Gate** — `verify.sh` rejects changes outside the brief's scope globs, then runs
   the brief's test command. A failure here produces feedback without any LLM call.
3. **Verify** — a read-only Claude session checks the diff against every acceptance
   criterion and returns a JSON verdict (`roles/verdict.schema.json`). A "pass" with
   blocking issues is treated as a fail. The worktree is restored afterwards.
4. **Decide** — `loop.sh` stops on pass, retries with feedback on fail, and escalates
   when the failure repeats, `max_rounds` is reached, the generator makes no changes,
   or the verifier flags the brief as a `task_problem`. A provider error is retried once.

`run.py` schedules the loops by dependency, merges passing branches into
`integ/<feature>` with `--no-ff`, runs the manifest's feature-wide test after each merge,
and ticks the brief's covered IDs in `tasks.md`.

Runtime files:

| Path | Contents |
|---|---|
| `.agents/runs/<id>/` | `task.md`, `status`, `gen-<r>.md`, `verdict-<r>.json`, `feedback-<r>.md`, logs |
| `.agents/worktrees/` | one worktree per brief plus `_integ-<feature>` |
| `.agents/features/<feature>/` | `feature.json`, `summary.json`, `review-<n>.json` |

## Troubleshooting

`status.sh <feature>` shows each brief's state. For anything not `merged`:

| State | Usual cause | Fix |
|---|---|---|
| `task_problem` | brief contradictory or untestable | rewrite the brief, `reset.sh <id>` |
| `escalated` | brief unclear or too big, or generator and verifier disagree | rewrite or split the brief, then `reset.sh`; or fix by hand in the worktree |
| `merge_conflict` | parallel briefs touched the same files | make scopes disjoint or add a dependency, `reset.sh <id>` |
| `integration_failed` | brief breaks the feature test once others are merged | read `.agents/runs/<id>/integ.log`, tighten the brief, `reset.sh <id>` |
| `error` | provider or CLI failure | read the `*.stderr` logs, then `reset.sh` and rerun |

Then rerun `python3 .specify/extensions/orchestrate/scripts/run.py <feature>`; merged briefs are skipped. The orchestrator command
handles these cases itself and asks you when a brief is blocked twice for the same
reason.

If `/speckit-orchestrate-run` is missing, check that the Claude integration is active
(`specify integration status`) and reinstall the extension.

## Development

```bash
git clone https://github.com/yourrlove/speckit-orchestrate.git
cd <a spec-kit test project>
specify extension add --dev <path-to-clone> --force   # reinstall after every edit
```

| Path | Purpose |
|---|---|
| `extension.yml` | manifest: command, config, `after_tasks` hook |
| `commands/speckit.orchestrate.run.md` | orchestrator instructions |
| `scripts/` | `run.py`, `loop.sh`, `generate.sh`, `verify.sh`, `review.sh`, `status.sh`, `reset.sh` |
| `scripts/lib/` | config loader, brief parser, shared shell setup |
| `roles/` | generator/verifier/reviewer prompts, brief template, JSON schemas |
| `config-template.yml` | defaults copied to `orchestrate-config.yml` |
| `workflows/` | workflow overlay replacing the `implement` step |

The loop logic can be tested without LLM calls by pointing `GEN_CMD` and `VERIFY_CMD`
at fake scripts (see `scripts/loop.sh`).

To release: bump `version` in `extension.yml`, add a `CHANGELOG.md` entry, commit, and
push a `v<version>` tag.

## License

[MIT](LICENSE)
