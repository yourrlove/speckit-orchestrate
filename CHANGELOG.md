# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [0.2.0] - 2026-12-12

### Added
- `gen_backend: t3` runs generators as T3 Code threads, which can be watched and can put
  questions to the orchestrator. The default, `opencode`, is unchanged.

## [0.1.3] - 2026-12-12

### Added
- `gen_agent` setting (default `build`), also overridable per brief as `GEN_AGENT`.

### Fixed
- Always pass `--agent` to `opencode run`. A project whose `default_agent` denies edits
  made every brief stall with "produced no changes".

## [0.1.2] - 2026-12-12

### Fixed
- Call `run.py` through `python3`: installing from a zip archive drops its executable
  bit, so `$S/run.py` failed with "permission denied".

## [0.1.1] - 2026-12-12

### Added
- README with installation, usage, configuration and troubleshooting.
- MIT `LICENSE` file, `CHANGELOG.md`.
- `repository` field in `extension.yml`.

### Changed
- `author` in `extension.yml` is now `yourrlove`.

## [0.1.0] - 2026-12-12

### Added
- `speckit.orchestrate.run` command: splits `tasks.md` into task briefs and runs them
  through OpenCode generators checked by Claude verifiers.
- Dependency scheduler (`run.py`) with parallel loops, merges into `integ/<feature>`,
  conflict and post-merge test detection, `tasks.md` ticking.
- Per-task loop with mechanical scope/test gate, JSON verdicts, stuck/max-rounds
  escalation and provider retry.
- Final Opus review of the integration branch.
- Optional `after_tasks` hook and a workflow overlay that replaces the `implement` step.

[0.2.0]: https://github.com/yourrlove/speckit-orchestrate/compare/v0.1.3...v0.2.0
[0.1.3]: https://github.com/yourrlove/speckit-orchestrate/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/yourrlove/speckit-orchestrate/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/yourrlove/speckit-orchestrate/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/yourrlove/speckit-orchestrate/releases/tag/v0.1.0
