# Agent instructions

- Keep `docs/revamp/` local and ignored. Never stage it or quote, summarize,
  or reference its contents in tracked files, commits, or PRs. If a requested
  brief is missing, ask the maintainer for a copy. Never recreate it.
  Finish any required local handoff and index updates separately.
- Leave `docs/upstream/` and historical benchmark results unchanged.
  Verify upstream fixes against this code before adapting them.
- Keep each PR focused on one change with checkable results. Prefer existing
  files. Comment only when the reason is unclear.
- Keep tracer failures out of the user's test suite. Drop support only for
  a documented technical limitation.
- Use Task for development. Keep tool versions in `Taskfile.yml` and
  SimpleCov setup in `spec/spec_helper.rb` so fixture processes stay isolated.
- Run `task check` before finishing. Keep it under ten seconds. Before a PR,
  follow the [contribution guide](.github/CONTRIBUTING.md).
- Never bypass Git hooks, run destructive Git commands, or add compatibility
  shims without explicit instructions.
