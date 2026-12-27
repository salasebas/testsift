# OSS benchmark results

TestSift 0.0.1 and rspec-tracer 2.0.0.rc.1 on an Apple M5 Pro with 48 GiB RAM,
Darwin 25.6.0 arm64. Each row compares median wall time on the same source tree.
The smoke suites ran for five rounds on RuboCop and three on Mastodon. Times
include startup. Differences use unrounded medians.

| Suite | Case | RSpec (s) | TestSift (s) | rspec-tracer (s) | Examples run by each tracer |
| --- | --- | ---: | ---: | ---: | ---: |
| RuboCop | full | 0.977 | 1.968 | 3.474 | 106 of 106 |
| RuboCop | warm | 0.977 | 1.219 | 1.651 | 0 of 106 |
| RuboCop | style_for | 0.985 | 2.095 | 4.055 | 113 of 113 |
| RuboCop | fault | 1.033 | 2.068 | 3.925 | 106 of 106 |
| Mastodon | full | 2.945 | 3.943 | 4.236 | 35 of 35 |
| Mastodon | warm | 2.945 | 2.502 | 2.590 | 0 of 35 |
| Mastodon | search_query_transformer | 3.082 | 4.135 | 4.464 | 41 of 41 |
| Mastodon | fault | 2.974 | 3.904 | 4.185 | 35 of 35 |

| Suite | Tracer | Extra recording (s) | Warm selection (ms) | Changed selection (ms) | Warm runs to break even | Failures caught per round |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| RuboCop | TestSift | 0.992 | 80.70 | 79.42 | never | 26 of 26 |
| RuboCop | rspec-tracer | 2.498 | 83.04 | 82.84 | never | 26 of 26 |
| Mastodon | TestSift | 0.997 | 36.37 | 36.91 | 3 | 1 of 1 |
| Mastodon | rspec-tracer | 1.291 | 38.36 | 37.46 | 4 | 1 of 1 |

Both tracers skipped every example on warm runs and lost none in these suites.
Both ran every example after the real changes and caught every injected failure.
Break-even assumes repeated unchanged runs. A slower warm run never repays the extra cost.

## Excluded runs

- On RuboCop `subset`, each tracer ran 1,905 of 3,021 examples. Identity collisions
  [lost 1,116 examples](https://github.com/salasebas/testsift/issues/54). Neither intentionally skipped any.
- On Discourse v2026.10.0 `smoke`, two turbo workers and multisite ran all 203 examples.
  Both tracers [saved only 186](https://github.com/salasebas/testsift/issues/55).

Both checks exited 1. The runner excluded both incomplete caches from timed rounds.

## Reproduce

Follow the [setup guide](README.md). RuboCop v1.92.2 used Ruby 3.4.12 and
RSpec Core 3.13.7. Mastodon v4.7.5 used Ruby 4.0.9 and RSpec Core 3.13.6.

```sh
task benchmark:oss -- --projects rubocop --suite smoke --tracers testsift,rspec-tracer \
  --testsift-version 0.0.1 --cases full,warm,changed,fault --changes style_for --repetitions 5
task benchmark:oss -- --projects mastodon --suite smoke --tracers testsift,rspec-tracer \
  --testsift-version 0.0.1 --cases full,warm,changed,fault --changes search_query_transformer --repetitions 3
```
