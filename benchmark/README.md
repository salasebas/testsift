# Benchmarks

Run from the repository root with the pinned Ruby.

```sh
task benchmark:smoke
task benchmark:full
```

Smoke runs `cold_ruby` and `warm_noop`. Full runs every scenario in
[`harness.rb`](harness.rb). The harness writes one JSON row per scenario to stdout
and a summary to stderr.

## Baseline limits

The harness compares each median with the corresponding median in
[`ratchet.json`](ratchet.json), scaled by Ruby engine. Ratios above 1.10× warn.
Ratios above 1.30× fail the per-PR full benchmark.
`parallel_tests_2_workers` is informational because process scheduling makes its
wall time variable.

To record an intentional change in performance, run `task benchmark:ratchet:update`
on comparable hardware or use the
[CI workflow](../.github/workflows/regen-ratchet.yml). Review the resulting diff
and explain any threshold change in the PR.

## Evidence

| Workload | Results | Reproduce |
| --- | --- | --- |
| Imported engine | [Report](results/2026-11-04-issue-3/REPORT.md) | [Commands](evidence/README.md) |
| Extracted engine | [Report](results/2026-11-04-issue-20/REPORT.md) | [Workloads](evidence/CURRENT_ENGINE.md), [replay](results/2026-11-04-issue-20/REPLAY.md) |
| Snapshot sharing and filter reuse | [Report](results/2026-11-08-issue-21/REPORT.md) | [Replay](results/2026-11-08-issue-21/REPLAY.md) |
| Ruby optimizations | [Report](results/2026-11-09-ruby-optimization/REPORT.md) | [Replay](results/2026-11-09-ruby-optimization/REPLAY.md) |
| OSS suites | [Results](oss/RESULTS.md) | [Run the benchmark](oss/README.md) |
| Definition mapping | [Decision and measurements](definition_map/README.md) | [Run the comparison](definition_map/README.md#reproduce) |

- [Optimization inventory](PERFORMANCE_INVENTORY.md)
- [Ruby Coverage and Rust assessment](COVERAGE_RUST_RESEARCH.md)
