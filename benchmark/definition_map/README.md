# Definition mapping with TracePoint

**No-go for [#60](https://github.com/salasebas/testsift/issues/60).** Do not replace loaded-file attribution.
`TracePoint(:class)` is cheap, but across 147 source edits that broke an example, the map it builds missed
failures in 11. The current selector missed none.

**The same candidate is worth testing as an opt-in pull request mode.** When the main branch runs the full suite, a pull
request only has to fail. It does not need every broken example. The candidate would have failed for all 147 edits
and for 13 of the 14 fixture cases. It selected 16% to 32% of the examples after those 147 edits, and the current
selector 69% to 100%. Coverage alone is not enough. It let 7 of the 14 fixture cases pass, including changed validations and associations.

**We stopped here and archived TestSift.** The next section explains why.

The benchmark changes only its own processes. TestSift behaves as before.

## Comparison with gitlab-crystalball

We ran gitlab-crystalball 1.1.3 with its coverage and described-class strategies. It generated its map on the pinned commit
and predicted from the diff. The TestSift side was a prototype that recorded with the candidate, then only read
the cache. When either tool selected nothing for a changed file, it ran the suite.

| | gitlab-crystalball | TestSift prototype |
| --- | ---: | ---: |
| RuboCop, breaking edits detected | 10 of 10 | 10 of 10 |
| RuboCop, examples run for three upstream commits | 67 / 49 / 1,040 | 1,184 / 1,168 / 1,709 |
| Mastodon, breaking edits detected | 4 of 4 | 4 of 4 |
| Mastodon, examples run for three upstream commits | 33 / 8 / 213 | 33 / 8 / 205 |
| Fixture app, breaking edits undetected | 3 of 14 | 1 of 14 |

TestSift always runs the 1,116 RuboCop examples that share an identity, which explains much of that gap. The fixture
difference includes edits to a validation, found through `instantiation.active_record` events. The Mastodon run stopped after four edits
because Docker shut down, and Discourse did not run. The machine was busy, so we report no times. The fixture row for TestSift
is the candidate's real selection from the next sections. The comparison script is not in the repository.

## What we compared

`TracePoint(:class)` records every file that opens a class or module, and `:end`
records where each body closes. Each policy starts from the files an example read or executed.

| Policy | Inputs of an example |
| --- | --- |
| `loaded` | Every project file loaded so far. This is the current selector. |
| `coverage` | Files where the example ran a line. This is what [#53](https://github.com/salasebas/testsift/issues/53) proposes. |
| `coverage-or-all` | `coverage`. An edit to a file that no example executed runs every example. |
| `opened` | `coverage`, plus every file that opens a class found in those files, or an ancestor of it. |
| `ancestors` | The same, starting only from the innermost class around each executed line. |
| `described` | `ancestors`, plus `described_class` and its ancestors, as [Crystalball](https://gitlab.com/gitlab-org/ruby/gems/crystalball/-/blob/main/lib/crystalball/map_generator/described_class_strategy.rb) does. |
| `instantiated` | `described`, plus classes from `instantiation.active_record` events. |
| `fallback` | `instantiated`. An edit to a file that no example reached runs every example. This is the full proposal in #60, called the candidate below. |

## Missed failures

Each edit changes one line or method in a file the suite loaded. Plain RSpec on the
edited source decides which examples break. One recorded run supplies the inputs of every policy, and
the runner computes offline what each policy would select. TestSift has no shadow mode yet, so this stands in for
[#9](https://github.com/salasebas/testsift/issues/9). Real selection matched the computed one in all 12
replays and 14 fixture runs below.

An edit is undetected when a policy runs none of the examples it broke, so the run would pass. It is partly missed when
the policy runs some of them. "Selected, breaking" is the mean over the edits that broke an example. "Selected, all" also
counts the edits that broke nothing. Half of the edits are in files that no example ran, so that column
overstates the share for a policy that then runs the whole suite.

| Suite | Breaking edits | Policy | Undetected | Partly missed | Missed / broken examples | Extra examples | Selected, breaking | Selected, all |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| RuboCop | 76 | Current (`loaded`) | 0 | 0 | 0 / 18,122 | 70,535 | 94.0% | 97.7% |
| | | `coverage` | 0 | 1 | 123 / 18,122 | 8,035 | 27.6% | 19.1% |
| | | `coverage-or-all` | 0 | 1 | 123 / 18,122 | 8,035 | 27.6% | 68.9% |
| | | `described` | 0 | 1 | 123 / 18,122 | 9,801 | 29.5% | 21.3% |
| | | Candidate (`fallback`) | 0 | 1 | 123 / 18,122 | 9,801 | 29.5% | 21.3% |
| Mastodon | 21 | Current (`loaded`) | 0 | 0 | 0 / 560 | 2,543 | 69.4% | 86.6% |
| | | `coverage` | 1 | 4 | 219 / 560 | 525 | 19.4% | 9.4% |
| | | `coverage-or-all` | 0 | 4 | 81 / 560 | 600 | 24.1% | 57.6% |
| | | `described` | 1 | 2 | 156 / 560 | 808 | 27.1% | 14.5% |
| | | Candidate (`fallback`) | 0 | 2 | 18 / 560 | 883 | 31.9% | 60.2% |
| Mastodon, eager loading | 33 | Current (`loaded`) | 0 | 0 | 0 / 258 | 6,771 | 100.0% | 99.0% |
| | | `coverage` | 0 | 3 | 43 / 258 | 755 | 13.8% | 8.7% |
| | | `coverage-or-all` | 0 | 3 | 43 / 258 | 755 | 13.8% | 60.2% |
| | | `described` | 0 | 2 | 39 / 258 | 878 | 15.6% | 11.1% |
| | | Candidate (`fallback`) | 0 | 2 | 39 / 258 | 878 | 15.6% | 61.3% |
| Discourse | 17 | Current (`loaded`) | 0 | 0 | 0 / 477 | 2,507 | 80.9% | 91.9% |
| | | `coverage` | 0 | 6 | 289 / 477 | 898 | 29.4% | 14.0% |
| | | `coverage-or-all` | 0 | 6 | 289 / 477 | 898 | 29.4% | 62.5% |
| | | `described` | 0 | 6 | 289 / 477 | 898 | 29.4% | 17.0% |
| | | Candidate (`fallback`) | 0 | 6 | 288 / 477 | 899 | 29.5% | 63.1% |

Of the 147 edits, 25 broke exactly one example. `described` and `instantiated` recovered 1 of the 607 failures that
`ancestors` missed. The drop from `ancestors` to the candidate on Mastodon comes from running the whole suite.
`opened` selected as much as `loaded` on RuboCop because every file opens `module RuboCop`. On the Rails suites it
selected about as much as `ancestors`. The runner prints every policy.

The candidate missed failures after these edits. We read the causes from the source.

| Cause | Edited lines |
| --- | --- |
| The example uses a class but runs no line in its files, and no signal names that class | Mastodon `instance.rb:12`, `removal_worker.rb:4`. With eager loading, `custom_filter_status.rb:17`, `favourite.rb:20`. Discourse `topic_bookmarkable.rb:4`, `bookmark.rb:26`, `post_bookmarkable.rb:7` |
| The code ran in setup shared by several examples, such as `fab!` | Discourse `password_hasher.rb:13`, `post_analyzer.rb:59`, `group.rb:137` |
| An earlier example ran the code and the process kept the result | RuboCop `config_loader.rb:239` |

The last two causes include edits inside method bodies. Coverage alone cannot attribute those
either, so a rule that keeps the loaded set only for constants and class bodies would also miss failures.

## Fixture edits

`task benchmark:definitions:check` runs real selection on a
[12-example app](../fixtures/definitions_app). [faults.yml](../fixtures/definitions_app/faults.yml)
names the examples each edit must break. The check fails if the current selector misses one.

| Edit | Broken | Current missed | Candidate missed, lazy / eager | `coverage-or-all` missed, lazy / eager |
| --- | ---: | ---: | ---: | ---: |
| Constant value | 1 | 0 | 1 / 0 | 1 / 0 |
| Validation made stricter | 1 | 0 | 0 / 0 | 1 / 1 |
| Validation removed | 2 | 0 | 1 / 1 | 2 / 2 |
| Association removed | 1 | 0 | 0 / 0 | 1 / 1 |
| Scope order | 1 | 0 | 0 / 0 | 0 / 0 |
| Concern validation removed | 2 | 0 | 1 / 1 | 0 / 0 |
| Base-class validation removed | 2 | 0 | 1 / 1 | 0 / 0 |

`coverage-or-all` is scored from a recording. One example runs a scope body in `book.rb`, so Coverage selects only that
example after an edit to a validation or association in the same file.

The candidate catches the examples in `RSpec.describe Book`. It misses the same checks made
through a service, where `Book.new(...).valid?` runs no line in `book.rb`. It misses the constant
under lazy loading because the example that loaded `limits.rb` counts as its only user.

## Cost of the events

`:class` added no measurable time to startup or examples. `:c_return` fires for every C method call. We divided
its example time by the Coverage-only time of the same round. The median ratio was 1.78 [1.60, 2.32] on RuboCop,
1.18 [1.04, 1.26] on Mastodon, and 1.18 [0.99, 1.23] on Discourse. For `:class` it was 0.97 or 0.98 on all three.

The first three rows of each suite run Coverage without TestSift, so they isolate the event. The last two run TestSift.
Times are medians of five interleaved rounds, with the minimum and maximum in brackets.

| Suite | Mode | Startup s | Examples s | Events |
| --- | --- | ---: | ---: | ---: |
| RuboCop, 2,357 examples | Coverage | 1.031 [0.986, 1.141] | 1.599 [1.479, 1.773] | 0 |
| | Coverage and `:class` | 1.015 [0.981, 1.128] | 1.449 [1.428, 1.669] | 7,185 |
| | Coverage and `:c_return` | 1.160 [1.147, 1.584] | 3.002 [2.630, 3.705] | 22,718,796 |
| | Current TestSift | 1.245 [1.024, 1.291] | 7.933 [7.237, 8.289] | |
| | Candidate | 1.066 [1.036, 1.327] | 6.862 [6.245, 7.433] | |
| Mastodon, 213 examples | Coverage | 2.420 [2.358, 2.676] | 7.598 [7.338, 8.316] | 0 |
| | Coverage and `:class` | 2.639 [2.354, 2.764] | 7.363 [7.174, 8.422] | 19,488 |
| | Coverage and `:c_return` | 2.533 [2.483, 2.802] | 8.977 [8.682, 9.965] | 21,141,120 |
| | Current TestSift | 2.572 [2.418, 2.696] | 9.716 [9.145, 10.057] | |
| | Candidate | 2.456 [2.422, 2.538] | 9.361 [8.870, 9.941] | |
| Discourse, 217 examples | Coverage | 2.640 [2.361, 4.604] | 17.585 [14.778, 20.860] | 0 |
| | Coverage and `:class` | 2.709 [2.427, 2.995] | 17.935 [14.308, 19.019] | 11,316 |
| | Coverage and `:c_return` | 2.903 [2.626, 3.100] | 20.740 [17.374, 21.588] | 43,375,261 |
| | Current TestSift | 2.621 [2.532, 3.444] | 20.954 [19.983, 23.475] | |
| | Candidate | 2.842 [2.461, 3.082] | 21.865 [16.832, 25.325] | |

The current and candidate ranges overlap on every suite. The machine's load average stayed between 2.9 and 6.1.

## Upstream commits and loaded files

Both selectors ran for real on the commits and the injected fault in [corpus.yml](../oss/corpus.yml).
Neither missed a failure. Only the fault broke an example, so the commits measure selection size, not safety.

| Suite | Edit | Examples | Current ran | Candidate ran | Broken |
| --- | --- | ---: | ---: | ---: | ---: |
| RuboCop | `style_for` | 2,364 | 2,364 | 1,184 | 0 |
| RuboCop | `comments_help` | 2,359 | 2,359 | 1,168 | 0 |
| RuboCop | `message_annotator` | 2,358 | 2,358 | 1,709 | 0 |
| RuboCop | fault | 2,357 | 2,357 | 1,177 | 26 |
| Mastodon | `search_query_transformer` | 219 | 219 | 33 | 0 |
| Mastodon | `settings_helper` | 213 | 213 | 8 | 0 |
| Mastodon | `account_merging` | 213 | 213 | 205 | 0 |
| Mastodon | fault | 213 | 213 | 27 | 1 |
| Discourse | `topics_filter` | 220 | 220 | 189 | 0 |
| Discourse | `sitemap` | 220 | 220 | 30 | 0 |
| Discourse | `topic_archetype` | 219 | 219 | 215 | 0 |
| Discourse | fault | 217 | 217 | 186 | 7 |

Mastodon selected the same examples with eager loading. TestSift always reruns the 1,116 RuboCop
examples that share an identity with another example. The missed-failure table leaves them out.

The full, current, and candidate runs of the three commits took these example times, added up. The machine was also
testing edits, so read them as a direction. Selection pays off when examples are slow. On RuboCop, recording
Coverage for each example costs more than skipping half of the suite saves.

| Suite | Plain RSpec | Current | Candidate |
| --- | ---: | ---: | ---: |
| RuboCop | 7.4 s | 42.2 s | 10.5 s |
| Mastodon | 25.6 s | 39.2 s | 14.7 s |
| Discourse | 60.5 s | 75.6 s | 51.1 s |

| Suite | Loaded files | Loaded before the first example | Of those, constants only | Of those, run by an example | Of those, reached by no signal |
| --- | ---: | ---: | ---: | ---: | ---: |
| RuboCop | 924 | 920 | 1 | 73 | 21 |
| Mastodon | 571 | 300 | 1 | 107 | 181 |
| Mastodon, eager loading | 1,512 | 1,404 | 1 | 206 | 1,136 |
| Discourse | 799 | 681 | 2 | 193 | 450 |

Spec files are left out. Files that define only constants are rare. With eager loading, the candidate
would still run the whole suite after an edit to 1,136 of Mastodon's 1,404 startup files.

## What `:class` reports

Checked on Ruby 3.2.11, 3.3.14, 3.4.12, and 4.0.9.

- It fires for `class Name`, `module Name`, and each reopening.
- It does not fire for `Class.new`, `Struct.new`, `Data.define`, or `const_set`.
- For `class << Name`, it fires on 3.2 and 3.3. On 3.4 and 4.0 it fires only with `--parser=parse.y`.
  The default Prism compiler does not emit it.

## Limits

- The suites are fixed subsets, listed as `definitions` in [corpus.yml](../oss/corpus.yml). Zero misses here do not prove the current selector is sound.
- Constants change by one literal, class-body calls disappear, and method bodies return `nil`. Each file
  gets at most one edit of each kind. Half of the edits fall in files that some example ran.
- The runner tests files that no example ran in batches of ten. It splits a batch when any result changes.
- An edit that stops the suite from loading does not count. A failing edit runs twice, and no result differed.
- [#56](https://github.com/salasebas/testsift/issues/56) also lists factories, shared contexts, views, YAML, and schema
  changes. This benchmark edits only the Ruby constants, class bodies, and methods described above. Views, YAML,
  and schema files use other observers, which are the same in every policy.

## Reproduce

Measured on 2026-12-28 on an Apple M5 Pro with 18 logical CPUs and 48 GiB RAM, Darwin 25.6.0 arm64.
Install the tools listed in the [OSS guide](../oss/README.md). Mastodon and Discourse need local Docker.

```sh
task benchmark:definitions:check
task benchmark:definitions -- --project rubocop --phases record,mutants,replay --mutants 40 --jobs 9
task benchmark:definitions -- --project mastodon --phases record,mutants,replay --mutants 40 --jobs 9
task benchmark:definitions -- --project mastodon --eager --phases record,mutants,replay --mutants 40 --jobs 9
task benchmark:definitions -- --project discourse --phases record,mutants,replay --mutants 40 --jobs 9
for project in rubocop mastodon discourse; do
  task benchmark:definitions -- --project "$project" --phases timing --rounds 5
done
```

The defaults are smaller: ten edits of each kind and three rounds. Run `timing` with no other load. The runner prints the tables and keeps raw rows, versions, and driver
hashes in `tmp/definitions/`.
