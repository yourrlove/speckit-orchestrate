# Task <ID>: <one-line title>

<!-- Written by the orchestrator to .agents/runs/<ID>/task.md.
     Every section is required. A criterion that cannot be checked by a command
     or by reading the diff is not a criterion: split the task or rewrite it. -->

## Goal
<What should exist or work after this task, in 1–3 sentences.>

## Context
<What the generator needs to know and cannot cheaply discover: relevant files,
existing patterns to follow, interfaces from dependency tasks, spec references.>

## Scope
Files the generator may create or modify (globs, one per line):
```scope
src/foo/**
tests/foo/**
```

## Out of scope
- <Things the generator must not do, e.g. refactor X, change public API Y.>

## Covers
<spec-kit task IDs from tasks.md this brief implements, e.g. T004, T005 — marked [X] when merged; "none" if not from tasks.md>

## Depends on
- <task IDs whose branches must be merged into BASE first, or "none">

## Acceptance criteria
1. <AC1: observable, testable behavior>
2. <AC2>

## Test command
```test
<single shell command run from the worktree root; exit 0 = pass>
```

## Overrides
<!-- Optional, KEY=value per line, e.g. VERIFY_EFFORT=high for risky tasks. -->
