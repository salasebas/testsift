# Run the OSS benchmark

Compare [results](RESULTS.md) for plain RSpec, TestSift, and rspec-tracer
on pinned RuboCop, Mastodon, and Discourse suites. A full campaign can take hours.
Start with RuboCop on Linux or macOS.

1. Install the project's Ruby version and tools from [corpus.yml](corpus.yml).
   The runner looks for Ruby under rv, rbenv, asdf, mise, chruby, or `/opt/rubies`.
2. Run from the TestSift repository root.

   ```sh
   task benchmark:oss -- --projects rubocop --suite smoke --tracers testsift,rspec-tracer --repetitions 1
   task benchmark:oss -- --projects rubocop,mastodon,discourse --suite smoke --output tmp/oss/corpus
   task benchmark:oss -- --help
   ```

Use a dedicated `--workdir` outside this repository with no hidden directories.
The default is `/var/tmp/testsift-oss`. The runner reuses clones and bundles
and clears tracer output before each run. It ignores personal Bundler settings.
Larger RuboCop suites can lose examples and exit 1 [#54](https://github.com/salasebas/testsift/issues/54).
To replay a run, repeat its command with the same TestSift revision or release,
a new output directory and `--lockfiles tmp/oss/corpus/metadata.json`.

Mastodon and Discourse need local Docker Compose and the loopback ports in
[services.yml](services.yml). Mastodon needs Node 22 or later and port 6379.
Discourse needs `psql` and defaults to serial RSpec. Turbo also needs
`redis-server` on PATH and one free port per worker starting at 10001.
Use `--runner turbo` to check parallel execution, including the multisite process.
Both released tracers can lose worker caches [#55](https://github.com/salasebas/testsift/issues/55).
The runner requires free ports and stops its services on exit. After an interrupted
run, use `docker compose -f benchmark/oss/services.yml stop` if needed.

## Read the report

Open `report.md` in the new output directory under `tmp/oss/`. Keep the raw
artifacts local. `summary.json` contains the metrics, `runs.jsonl` records each
command, and `metadata.json` includes versions, options, and lockfiles.

By default, the runner measures TestSift from `HEAD` for five rounds.
Each shuffled round includes plain RSpec on the same source as each tracer.
`changed` applies an upstream patch and `fault` injects a defect. Use
`--projects` with `--changes` to select patches. Setup, cache restoration,
independent RSpec checks, and cache priming stay outside the timings.
`coverage_control` runs RSpec with line coverage alone. `invalidated` changes
the tracer configuration and requires a full run.

| Metric | Definition |
| --- | --- |
| vs RSpec | Whole-command p50 divided by the matching RSpec p50. Below 1 means faster. |
| Recording | Cold traced p50 minus plain RSpec p50 on the original suite. |
| Selection | Median time computing filters and selecting examples, summed across workers. Includes lazy cache reads during selection. Excludes boot, initial cache loading and test execution. |
| Failure recall | Oracle failures reproduced by ID across rounds divided by all oracle failures. No failures gives `n/a`. |
| Break-even | Additional unchanged runs to recover recording overhead. Divide overhead by the savings per warm run and round up. Zero means no cost to recover. `never` means no savings. |

A skipped example needs a matching skip in the tracer cache. Other missing
examples count as lost, including identity collisions. Full runs must execute
every example. Missed failures can overlap either group.

A lost example, missed failure, failure mismatch, bad worker exit, or incomplete
cache invalidates the sample and makes the campaign exit 1. Invalid samples
stay in the diagnostics. Ratios require complete, valid rounds on both sides.
