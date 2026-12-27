# Imported-engine benchmark

The driver extracts the requested Git revision into a new output directory. It
defaults to `f13851f7b3393aaafa7c7df088c1605747f07ce5`. Use the pinned Ruby on
Linux or macOS. The task installs both fixture bundles and prepares the Rails
test database before timing.

```sh
bundle install
task benchmark:evidence -- --output tmp/evidence-stock
```

Use a fresh `--output` for every run. Short runs check correctness. The default
is 20 clean and three profiled repetitions per cell in seeded shuffled order.

```sh
task benchmark:evidence -- --fixtures ruby --modes lines --repetitions 1 --profiles 1 --output tmp/evidence-smoke
task benchmark:evidence -- --lockfiles benchmark/results/2026-11-04-issue-3/stock/metadata.json --output tmp/evidence-replay
task benchmark:evidence -- --variants stock,share_snapshot --fixtures rails --modes lines,branches --cases full,changed_input,fault --output tmp/evidence-shared
task benchmark:evidence:input-fault -- --modes lines --cases fault --repetitions 20 --profiles 0 --output tmp/evidence-input-fault
```

To isolate VM snapshot and scan costs, use actual executable Ruby files. Set
`TOUCHED=500` to exercise dense execution in this workload.

```sh
for mode in off lines branches tracepoint; do
	FILES=500 BRANCH_SITES=60 ITERATIONS=20 MODE="$mode" task benchmark:coverage:real
done
```

## Measurement

- The timer covers the complete subprocess through exit. Warm and changed runs
  restore identical seed bytes outside the timer. Production cache reads and
  writes stay inside it. The fixtures have no remote cache.
- The matched `coverage_control` starts Coverage at the same point as the tracer.
  `dependency` suppresses line deltas and final coverage JSON in the benchmark.
  `lines` keeps default reports. `branches` adds the same branch export to both
  commands. The benchmark disables the Rails fixture's implicit SimpleCov setup.
- Fault cases compare failures with an independent full RSpec run of the same
  defect. The input-fault task exits nonzero after recording missed failures or
  mismatched statuses. The check covers the chosen mutations.
- `metadata.json` records revisions, Ruby, options, and lockfiles. `runs.jsonl`
  records commands, sample order, timings, memory, allocations, and example IDs.
  `summary.json` reports nearest-rank p50 and p95 separately for clean and
  profiled rows. Method counters exclude nested instrumented calls.
- Peak RSS is the highest single-process peak in the waited tree. Allocation
  counts cover Ruby objects after bootstrap through exit, summed across workers.
