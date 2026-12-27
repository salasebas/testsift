# How TestSift selects RSpec examples

TestSift caches the inputs each example used on a previous run. A cached
pass can save time only when the next run knows which inputs to compare.

## From discovery to selection

1. [Engine](lib/testsift/engine.rb) starts the observers, loads the previous
   snapshot, and compares file digests. If `Gemfile.lock`, `.ruby-version`,
   `.testsift`, the TestSift version, or the set of files loaded at startup
   changes, TestSift runs the whole suite.
2. [Filter](lib/testsift/tracker/filter.rb) selects interrupted, flaky,
   failed, and pending examples. The [dependency graph](lib/testsift/tracker/dependency_graph.rb)
   maps changed files back to examples. The first matching reason wins.
3. [RunnerHook](lib/testsift/rspec/runner_hook.rb) registers examples and
   their `tracks:` declarations before it filters the suite.
   [Metadata](lib/testsift/rspec/metadata.rb) combines declarations from
   each example and its ancestor groups because RSpec can replace a
   parent's nested hash.
4. The engine checks declared environment variables after registration.
   A change to a global variable selects every example. A change to a
   group variable selects that group's examples. New examples always run.

## What a run records

[ReporterHook](lib/testsift/rspec/reporter_hook.rb) forwards RSpec events
to the engine. For each example, the engine compares Ruby coverage before
and after execution. It adds loaded files, observed reads, Rails events,
and declared files to the example's dependencies.

An [input](lib/testsift/tracker/input.rb) has an identity and a digest.
The kind and path identify the input. The digest tells TestSift whether
its contents changed. A declared file remains a dependency even if a
Rails event also identifies it.

At the end of the run, the engine saves the results and carries forward
coverage for skipped examples. A line in that combined report may have
run only on an earlier revision. A pass after a failure marks the example
as flaky. That flag persists in the cache.

## Soundness model

TestSift can rerun too many examples when it assigns an input too broadly.
It can skip a needed example when it never observed an input.

| Input | What TestSift can detect | Limit |
| --- | --- | --- |
| Ruby code | Changes to recorded project files | A constant lookup can leave no coverage change. By default, [loaded files](lib/testsift/tracker/loaded_files_tracker.rb) also count as inputs to later examples. Eager loading can make an edit rerun the whole suite. |
| Declared files | Edits and deletions of previously matched files | A new file used only at runtime has no cached dependents. |
| Environment | Changes to named values | Unset and empty values have the same digest. A wildcard can lose a name when the variable disappears. |
| File reads | Reads through [supported methods](lib/testsift/tracker/io_hooks.rb) on the example thread | Native code, other threads, and child processes can bypass the hooks. |
| Rails views and translations | [Render events](lib/testsift/rails/notifications.rb) and [I18n file loads](lib/testsift/rails/i18n_tracking.rb) | Another thread or a custom translation backend can bypass these observers. |
| Active Record | With SQL notifications enabled, a query links the example to the schema files | Cleanup queries count too. Database rows and individual tables have no separate fingerprints. |

Dynamic code, undeclared environment variables, and external services can
affect an example without changing a recorded input. [Declare known inputs](README.md#when-selection-can-miss-a-test)
or run the whole suite.

## Cache corruption recovery

The [storage backend](lib/testsift/storage/backend.rb) reads the latest
snapshot. A missing, corrupt, or incompatible cache causes a full run.
TestSift writes a fresh snapshot at the end. Incompatible format changes
require a new [schema version](lib/testsift/storage/schema.rb).

[Remote cache tasks](lib/testsift/remote_cache/user_tasks.rb) try candidate
Git revisions until a backend restores a valid cache. S3 and shared
directories use archives. Redis stores files in a hash.
A failed download leaves the job without a remote result. An upload failure
logs a warning and preserves the test result.

The [storage contracts](spec/contracts/storage_backend.rb) and
[remote cache contracts](spec/contracts/remote_cache_backend.rb) define
the behavior each backend must support.

## Parallel runs and reports

[ParallelTests](lib/testsift/rspec/parallel_tests.rb) activates when both
`TEST_ENV_NUMBER` and `PARALLEL_TEST_GROUPS` are set. Workers read the shared
cache and write separate snapshots. One worker waits for completion markers,
merges results, emits reports, and cleans up worker directories.

The [reporter registry](lib/testsift/reporters/registry.rb) logs failures
and continues with the next reporter. JSON and HTML share a
[payload builder](lib/testsift/reporters/payload_builder.rb).
The [HTML build guide](lib/testsift/reporters/html/README.md) covers the
committed frontend bundle.

See the [engine extraction measurements](benchmark/engine_extraction.json)
and [original verification notes](https://github.com/salasebas/testsift/blob/58180881670f80d3684e44011f6f32144a0ccc6b/docs/internals/ENGINE_EXTRACTION.md)
for the change that separated the engine from RSpec.
