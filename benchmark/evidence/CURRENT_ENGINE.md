# Extracted-engine benchmark

## Prepare the host

Use the pinned Ruby, `tar`, a C compiler, and `/usr/bin/time` on Linux or macOS.
The task installs both fixture bundles. Use the same host for paired comparisons.

```sh
bundle install
task benchmark:evidence:current -- --output tmp/current-engine
task benchmark:evidence:docker -- task benchmark:evidence:current -- --output tmp/linux-current
```

The driver archives revision `e225fbf` by default. Use `--revision SHA` to
override it and `--lockfiles PATH` to replay dependency resolutions from retained
metadata. Each run needs a fresh output directory. Defaults are 20 clean and
three profiled repetitions per cell.

## Choose a workload

Use `--fixtures ruby --corpus NAME` for generated workloads. Each example executes
Ruby methods and checks values read through the I/O hooks.

| Corpus | Ruby files | Branch sites per file | Examples | Files called per example | JSON inputs | Eager load |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `sparse` | 100 | 8 | 1,000 | 1 | 100 | No |
| `dense` | 100 | 32 | 1,000 | 20 | 500 | No |
| `eager` | 500 | 32 | 1,000 | 1 | 1,000 | Yes |
| `large` | 100 | 8 | 10,000 | 1 | 1,000 | No |

Pass `--corpus-file PATH` for custom JSON dimensions. Keys are `files`,
`branch_sites`, `examples`, `fanout`, `inputs`, and boolean `eager`. Sizes must
be positive integers, and `fanout` must be at most `files`.

```sh
task benchmark:evidence:current -- --fixtures ruby --corpus sparse --modes dependency,lines,branches --cases full,warm,input_fault --repetitions 3 --profiles 1 --output tmp/current-sparse
task benchmark:evidence:current -- --fixtures ruby --corpus large --modes dependency --workers 4 --cases parallel_full --repetitions 3 --profiles 1 --output tmp/current-workers
```

Worker runs accept `--workers 1` through `--workers 4` with the JSON backend. Add
`--backend json --serializer msgpack` or `--backend sqlite` to compare storage
with the same corpus, modes, cases, and fixture dependencies. SQLite runs serially.

## Measurement and limits

- Source and input faults compare failing example IDs with independent full
  RSpec runs. In generated fixtures, full, invalidated, and merged runs also
  verify that persisted graphs contain the dependencies specified by the corpus.
  Extra conservative dependencies can raise the selected ratio.
- `metadata.json` records source and driver revisions, corpus identity, options,
  environment, and lockfiles. `runs.jsonl` retains raw samples, commands, cache
  identities, and oracle diagnostics. Compare clean command timings. Use exclusive
  profiles to locate work. With three samples, p95 is the maximum.
- Use `benchmark:evidence:memory` for separate allocator sampling. The sampled
  high-water value is a lower bound that includes Ruby heap arenas. Probe overhead
  affects profiled timings. Waited-tree RSS is the highest single-process peak.
- Use `benchmark:evidence:startup` with `--cases unwrapped_plain` for RSpec
  discovery with `--dry-run`. The discovered IDs count example definitions.
- `dependency` suppresses line-report work for the benchmark. `lines` keeps
  default reports. `branches` exports the same branch data for traced runs and
  matched Coverage controls.
- The fixtures have no remote cache. External seed copies reset experiment state.
  The timer covers production cache reads and writes.

Compare installed Ruby runtimes and YJIT on real Coverage workloads.

```sh
task benchmark:evidence:runtime -- --rubies /path/to/ruby-3.3.10/bin/ruby,/path/to/ruby-3.4.12/bin/ruby,/path/to/ruby-4.0.9/bin/ruby --output tmp/current-runtime.json
```

That experiment measures generated methods with sparse and dense execution. Use
the saved actual YJIT status. Runtime results alone cannot establish application
speedup or dependency equivalence.
