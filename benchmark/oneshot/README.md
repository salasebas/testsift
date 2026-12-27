# One-shot coverage and test selection

**No-go for [#69](https://github.com/salasebas/testsift/issues/69).**
Keep TestSift's current coverage adapter. Restarting one-shot coverage for each
example missed both uses of a preloaded method. Keeping one-shot coverage
installed missed the second use. Neither collector can supply branch counts.

On the changed source, the TestSift port of GitLab's strategy selected zero examples in all
five rounds. It missed all three Rails failures and all 26 RuboCop failures
each time. TestSift caught all 29. The persistent one-shot prototype caught
them only with all 308 and 106 examples running. The regular counter prototype
passed the isolated check, but its wall-time ranges overlap the current line
collector's on both suites. Neither suite shows a reliable gain for a collector
that preserves repeated hits.

The experiment changes only the benchmark processes. The `gitlab` row measures
the [Crystalball !6 strategy](https://gitlab.com/gitlab-org/ruby/gems/crystalball/-/merge_requests/6)
inside TestSift. Only the `crystalball*` rows run the actual gem, with its own
map, predictor and RSpec runner.

## What the gem caught on RuboCop

With [`DescribedClassStrategy`](https://gitlab.com/gitlab-org/ruby/gems/crystalball/-/blob/94f7fd81585047791179434f5a420ecc0b298237/docs/map_generators.md),
both Crystalball collectors ran 60 of 106 examples and caught all 26 failures.
TestSift caught the same failures and ran 106. The map links
`lib/rubocop/cop/style/for.rb` to `for_spec.rb[1]`, the group describing
`RuboCop::Cop::Style::For`. Removing just the class strategy from the one-shot
configuration removed that link. The gem then selected zero examples.

This is one change to a class named by its spec. It supports testing
[definition mapping](https://github.com/salasebas/testsift/issues/60) as a way
to narrow TestSift's dependencies. The [corpus comparison](https://github.com/salasebas/testsift/issues/56)
still needs commit replays, stale maps, other fault types, Mastodon and Discourse.

## Why the collectors disagree

[Coverage in Ruby 3.3](https://docs.ruby-lang.org/en/3.3/Coverage.html)
and [Ruby 3.4](https://docs.ruby-lang.org/en/3.4/Coverage.html) is process-wide.
Ruby instruments files when it loads them. The configuration probe recorded
`Coverage.start(oneshot_lines: true)` after setting `coverage_modes :oneshot_lines`.
Ruby returned `{oneshot_lines: [1]}` for a method definition. TestSift's
[adapter](../../lib/testsift/tracker/coverage_adapter.rb) reads `:lines` and
normalized that entry to `nil`. A file containing only a newline also appeared
in the result, with `{oneshot_lines: []}`. A key identifies a tracked file.
It cannot prove that the example executed a line.

| Mode | What the benchmark measures |
| --- | --- |
| `plain` | Unwrapped RSpec on the entire fixture or pinned suite. |
| `lines` | Current TestSift with line counts. Coverage starts before the application loads. |
| `branches` | Current TestSift with lines and branches, including the project branch export used by the [evidence driver](../evidence/boot.rb). |
| `gitlab` | Start `oneshot_lines` in the first before hook. Read `Coverage.result(stop: true, clear: true).keys` in the last after hook. No coverage runs at boot. |
| `resident` | Set up one-shot coverage before the application loads. Resume and suspend around each example. Read and clear without stopping. Attribute nonempty line lists. |
| `counters` | Keep the same session and hook boundaries as `resident`, with ordinary line counters. Attribute files with a positive count. |
| `crystalball` | GitLab Crystalball 1.1.3 with `CoverageStrategy` and `DescribedClassStrategy`. |
| `crystalball-oneshot` | Same gem and predictor, with `OneshotCoverageStrategy` and `DescribedClassStrategy`. |
| `crystalball-oneshot-only` | Same gem and predictor, with `OneshotCoverageStrategy` alone. |

[GitLab's implementation](https://gitlab.com/gitlab-org/ruby/gems/crystalball/-/blob/94f7fd81585047791179434f5a420ecc0b298237/lib/crystalball/map_generator/oneshot_coverage_strategy.rb)
and [RSpec hooks](https://gitlab.com/gitlab-org/ruby/gems/crystalball/-/blob/94f7fd81585047791179434f5a420ecc0b298237/lib/crystalball/map_generator.rb)
supply the lifecycle. See the [MIT notice](CRYSTALBALL-LICENSE).
The port refuses an occupied session and checks for a replacement owner before
clearing counters. It omits GitLab's forced restart of an existing session.
[SimpleCov](https://github.com/simplecov-ruby/simplecov#usage) starts before
application code and needs cumulative data. Keep the existing TestSift path
for SimpleCov. The checks verify its branch data survives a rejected install.

The three prototypes use TestSift's filters, cache, and selector. They omit
line reports. The loaded-file tracker gets the union of observed keys for
`gitlab` and the full key set for both persistent collectors.

## Isolated attribution check

Two examples call a preloaded method through a setup hook. The third example
uses neither file. Changing the method makes the first two fail in plain RSpec.
The check disables transitive tracking and records the coverage adapter's inputs
before TestSift adds other dependencies. This prevents broad invalidation from
[masking attribution errors](https://github.com/salasebas/testsift/issues/53).

| Mode | First | Second | Control | Reran after edit | Missed failures |
| --- | --- | --- | --- | ---: | ---: |
| lines | Both files | Both files | Neither | 2 | 0 |
| gitlab (TestSift port) | Neither | Neither | Neither | 0 | 2 |
| resident | Both files | Neither | Neither | 1 | 1 |
| counters | Both files | Both files | Neither | 2 | 0 |

Stopping coverage discards the instrumentation for preloaded files. Clearing
one-shot data leaves the file visible but does not rearm a line after its first
hit. Regular counters can observe the next call. A separate example raises
`Interrupt` and checks that the next capture starts clean.

## Suite measurements

Measured on 2026-12-27 at TestSift `904ccff` on an Apple M5 Pro with 18 logical
CPUs and 48 GiB RAM, Darwin 25.6.0 arm64. Rails 7.2.4 ran on MRI 3.3.14.
The [pinned RuboCop smoke suite](../oss/corpus.yml) ran on MRI 3.4.12 at
[v1.92.2](https://github.com/rubocop/rubocop/tree/d6ef1f955827ed04696af6d263ca44c532da0618).
Both suites used rspec-core 3.13.7 and one worker. The RuboCop oracle covers the 106 examples
in the three pinned spec files. It does not cover the rest of RuboCop.

On RuboCop, the gem uses GitLab's [two-step workflow](https://gitlab.com/gitlab-org/ruby/gems/crystalball/-/blob/94f7fd81585047791179434f5a420ecc0b298237/docs/index.md).
Each cold run records a fresh YAML map with `CRYSTALBALL=true`. The
`crystalball` command compares the working tree to that map's commit with
the default `ModifiedExecutionPaths` and `ModifiedSpecs` predictors. RSpec's
default path points to a directory without specs so an empty prediction runs
zero examples. The age warning reflects the pinned commit's timestamp.
The map was generated immediately before the edit in every pair. The regular
map used 10,856 bytes, the one-shot map with class tracking used 1,313 bytes
and the one-shot map alone used 466 bytes.

A separate [current-engine profile](../evidence/CURRENT_ENGINE.md) of the
308 Rails examples recorded 620 calls to `Coverage.peek_result` with branches.
They took 7.779 of 11.829 seconds (65.8%). With lines alone, 619 calls took
0.659 of 3.824 seconds (17.2%). This is one instrumented run per mode.
The [77.8% profile](../results/2026-11-04-issue-3/REPORT.md) predates
[snapshot sharing](../results/2026-11-08-issue-21/REPORT.md). The hosts and
revisions differ. Use the current line run to judge potential savings for a
dependency collector. Even eliminating all snapshot time in that line profile
would save at most 0.659 seconds if the rest of the work stayed constant.

Each pair starts with an empty cache or map, then uses that recording in a
new process after a source change. Rails inverts the comparison in
`FeatureFlags.enabled?`. RuboCop changes the Style/For offense message.
Each changed run is compared by example ID against plain RSpec on the same fault.
Setup and edits fall outside the timer. The timer includes process startup,
discovery, selection, execution, and reporting. The runner rotates the mode
order each round with RSpec seed 30031. Other processes used the host during
the run. Treat overlapping ranges as inconclusive.

Wall time and peak RSS are medians of five clean runs. Brackets show the
minimum and maximum wall times. Reads and read time sum Ruby's `peek_result`
and `result` calls in a separate profile per row. Read time excludes starting
coverage, processing the returned data, and writing reports. Selected and
missed counts are per run. Loaded-file tracking stays on for the suites.
A missed failure invalidates the timing as evidence
of a speedup.

### Rails

| Mode | Source | Wall s, median [min, max] | Peak MiB | Reads | Read ms | Selected | Missed |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| plain | cold | 3.582 [2.492, 6.126] | 175 | 0 | 0 | 308 | 0 |
| plain | changed | 3.054 [2.184, 4.208] | 178 | 0 | 0 | 308 | 0 |
| lines | cold | 5.328 [3.884, 6.962] | 232 | 619 | 1240 | 308 | 0 |
| lines | changed | 5.238 [3.678, 8.255] | 231 | 619 | 992 | 308 | 0 |
| branches | cold | 12.215 [10.898, 13.373] | 266 | 620 | 9931 | 308 | 0 |
| branches | changed | 12.254 [10.706, 15.254] | 268 | 620 | 9431 | 308 | 0 |
| gitlab (TestSift port) | cold | 4.678 [2.755, 5.118] | 205 | 308 | 369 | 308 | 0 |
| gitlab (TestSift port) | changed | 1.422 [1.118, 1.870] | 120 | 0 | 0 | 0 | 3 |
| resident | cold | 3.654 [3.187, 5.189] | 219 | 309 | 404 | 308 | 0 |
| resident | changed | 3.822 [3.340, 5.691] | 223 | 309 | 449 | 308 | 0 |
| counters | cold | 4.999 [4.016, 11.352] | 249 | 309 | 972 | 308 | 0 |
| counters | changed | 5.200 [3.538, 11.409] | 249 | 309 | 1163 | 308 | 0 |

### RuboCop

| Mode | Source | Wall s, median [min, max] | Peak MiB | Reads | Read ms | Selected | Missed |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| plain | cold | 1.114 [0.958, 1.561] | 115 | 0 | 0 | 106 | 0 |
| plain | changed | 1.256 [0.999, 1.456] | 118 | 0 | 0 | 106 | 0 |
| lines | cold | 2.518 [2.231, 2.670] | 291 | 215 | 236 | 106 | 0 |
| lines | changed | 2.561 [2.372, 3.035] | 278 | 215 | 227 | 106 | 0 |
| branches | cold | 4.825 [4.531, 5.561] | 257 | 216 | 2706 | 106 | 0 |
| branches | changed | 4.977 [4.611, 5.541] | 276 | 216 | 2629 | 106 | 0 |
| gitlab (TestSift port) | cold | 1.436 [1.298, 1.635] | 115 | 106 | 129 | 106 | 0 |
| gitlab (TestSift port) | changed | 1.104 [1.070, 1.458] | 118 | 0 | 0 | 0 | 26 |
| resident | cold | 1.696 [1.553, 2.029] | 235 | 107 | 77 | 106 | 0 |
| resident | changed | 1.738 [1.649, 2.274] | 235 | 107 | 104 | 106 | 0 |
| counters | cold | 2.518 [2.292, 2.679] | 295 | 107 | 236 | 106 | 0 |
| counters | changed | 2.346 [2.282, 2.859] | 268 | 107 | 234 | 106 | 0 |
| crystalball | cold | 1.905 [1.729, 2.268] | 171 | 212 | 180 | 106 | 0 |
| crystalball | changed | 1.431 [1.415, 1.669] | 120 | 0 | 0 | 60 | 0 |
| crystalball-oneshot | cold | 1.635 [1.473, 2.095] | 121 | 106 | 95 | 106 | 0 |
| crystalball-oneshot | changed | 1.323 [1.206, 1.784] | 117 | 0 | 0 | 60 | 0 |
| crystalball-oneshot-only | cold | 1.549 [1.201, 2.348] | 117 | 106 | 106 | 106 | 0 |
| crystalball-oneshot-only | changed | 1.354 [1.060, 1.463] | 109 | 0 | 0 | 0 | 26 |

## Reproduce

Install the Ruby versions above and the repository bundle. Use a new output
directory and a dedicated workspace outside the repository with no hidden
path components. The OSS task reuses the workspace and clears tracer outputs.

```sh
task benchmark:evidence:current -- --revision HEAD --fixtures rails --cases full --modes branches,lines --repetitions 0 --profiles 1 --output tmp/initial
task benchmark:oneshot:check
task benchmark:oneshot -- tmp/oneshot /tmp/testsift-oneshot
ruby benchmark/oneshot/report.rb tmp/oneshot
```

The campaign runs the isolated checks before timing. Keep `runs.jsonl`, RSpec
JSON, logs, resource counters, and branch exports local. Round zero contains
the profiles. Rounds one through five supply wall time and peak RSS.
