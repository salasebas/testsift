# OSS benchmark results

TestSift 0.0.1 and rspec-tracer 2.0.0.rc.1 on an Apple M5 Pro with 48 GiB RAM,
Darwin 25.6.0 arm64. Each row compares median wall time on the same source tree.
The serial smoke suites ran for five rounds on RuboCop and three each on
Mastodon and Discourse. Times include startup. Differences use unrounded medians.

| Suite | Case | RSpec (s) | TestSift (s) | rspec-tracer (s) | Examples run by each tracer |
| --- | --- | ---: | ---: | ---: | ---: |
| RuboCop | full | 0.922 | 1.755 | 3.038 | 106 of 106 |
| RuboCop | warm | 0.922 | 1.151 | 1.547 | 0 of 106 |
| RuboCop | style_for | 0.918 | 1.825 | 3.710 | 113 of 113 |
| RuboCop | fault | 0.935 | 1.857 | 3.580 | 106 of 106 |
| Mastodon | full | 2.985 | 3.735 | 4.157 | 35 of 35 |
| Mastodon | warm | 2.985 | 2.470 | 2.479 | 0 of 35 |
| Mastodon | search_query_transformer | 3.236 | 4.069 | 4.424 | 41 of 41 |
| Mastodon | fault | 2.900 | 3.703 | 4.053 | 35 of 35 |
| Discourse | full | 16.888 | 19.866 | 21.792 | 203 of 203 |
| Discourse | warm | 16.888 | 2.463 | 3.348 | 0 of 203 |
| Discourse | topics_filter | 16.900 | 20.220 | 23.067 | 206 of 206 |
| Discourse | fault | 17.032 | 19.911 | 22.999 | 203 of 203 |

| Suite | Tracer | Extra recording (s) | Warm selection (ms) | Changed selection (ms) | Warm runs to break even | Failures caught per round |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| RuboCop | TestSift | 0.834 | 81.22 | 80.03 | never | 26 of 26 |
| RuboCop | rspec-tracer | 2.117 | 83.87 | 82.23 | never | 26 of 26 |
| Mastodon | TestSift | 0.750 | 32.61 | 27.66 | 2 | 1 of 1 |
| Mastodon | rspec-tracer | 1.172 | 33.39 | 29.46 | 3 | 1 of 1 |
| Discourse | TestSift | 2.978 | 106.43 | 110.75 | 1 | 7 of 7 |
| Discourse | rspec-tracer | 4.904 | 117.81 | 114.87 | 1 | 7 of 7 |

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

Follow the [setup guide](README.md). The 121 timed samples used driver
`533ad58`. RuboCop v1.92.2 and Discourse v2026.10.0 used Ruby 3.4.12.
Mastodon v4.7.5 used Ruby 4.0.9. RSpec Core was 3.13.7 on RuboCop and 3.13.6 elsewhere.

```sh
task benchmark:oss -- --projects rubocop --suite smoke --tracers testsift,rspec-tracer \
  --testsift-version 0.0.1 --cases full,warm,changed,fault --changes style_for --repetitions 5
task benchmark:oss -- --projects mastodon --suite smoke --tracers testsift,rspec-tracer \
  --testsift-version 0.0.1 --cases full,warm,changed,fault --changes search_query_transformer --repetitions 3
task benchmark:oss -- --projects discourse --suite smoke --tracers testsift,rspec-tracer \
  --testsift-version 0.0.1 --cases full,warm,changed,fault --changes topics_filter --repetitions 3
```
