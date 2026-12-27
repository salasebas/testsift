# Run the OSS benchmark

Compare [results](RESULTS.md) for plain RSpec, TestSift, and rspec-tracer
on pinned RuboCop, Mastodon, and Discourse suites. A full campaign can take hours.
Start with RuboCop on Linux or macOS.

1. Install the project's Ruby version and tools from [corpus.yml](corpus.yml).
   The runner looks for Ruby under rv, rbenv, asdf, mise, chruby, or `/opt/rubies`.
2. Run from the TestSift repository root.

   ```sh
   task benchmark:oss -- --projects rubocop --suite smoke --repetitions 1
   task benchmark:oss -- --help
   ```

Use a dedicated `--workdir` outside this repository with no hidden directories.
The default is `/var/tmp/testsift-oss`. The runner reuses clones and bundles
and clears tracer output before each run.

Mastodon and Discourse need Docker Compose and the loopback ports in
[services.yml](services.yml). Mastodon needs Node 22 or later and port 6379.
Discourse needs `psql` and `redis-server` on PATH. Use `--runner rspec` for serial
Discourse runs. The default `turbo` runner also starts a multisite process.

## Read the report

Open `report.md` in the new output directory under `tmp/oss/`. Keep the raw
artifacts local. `summary.json` contains the metrics, `runs.jsonl` records each
command, and `metadata.json` includes versions, options, and lockfiles.

Each shuffled round includes plain RSpec on the same source as each tracer.
`changed` applies an upstream patch and `fault` injects a defect. Use
`--projects` with `--changes` to select patches. Setup, cache restoration,
independent RSpec checks, and cache priming stay outside the timings.

| Metric | Definition |
| --- | --- |
| vs RSpec | Whole-command p50 divided by the matching RSpec p50. Below 1 means faster. |
| Recording | Cold traced p50 minus plain RSpec p50 on the original suite. |
| Selection | Median time in the tracer's RSpec selection hook, summed across workers. Excludes boot, cache loading, and test execution. |
| Failure recall | Oracle failures reproduced by ID across rounds divided by all oracle failures. No failures gives `n/a`. |
| Break-even | Additional unchanged runs to recover recording overhead. Divide overhead by the savings per warm run and round up. Zero means no cost to recover. `never` means no savings. |

A skipped example needs a matching skip in the tracer cache. Other missing
examples count as lost, including identity collisions. Full runs must execute
every example. Missed failures can overlap either group.

A lost example, missed failure, failure mismatch, bad worker exit, or incomplete
cache invalidates the sample and makes the campaign exit 1. Invalid samples
stay in the diagnostics. Ratios require complete, valid rounds on both sides.
