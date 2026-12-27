# Ruby Coverage and Rust

Source review on 2026-11-04 for the imported engine at
`f13851f7b3393aaafa7c7df088c1605747f07ce5`. The review did not build an
extension or measure native speedups.

## Snapshot costs

MRI maintains counters in C. Each `Coverage.peek_result` duplicates line arrays
for tracked files, rebuilds branch hashes in branch mode, and scans object space
in method mode. The imported engine asks for a separate result to get loaded-file
keys. Sharing the snapshot removes the redundant producer call. A native
consumer of the public snapshots still pays for producing those snapshots.
[Coverage source in MRI 3.3.10](https://github.com/ruby/ruby/blob/343ea050023cfc0374fdea6fdf625b2f57b716a4/ext/coverage/coverage.c)

Prototype batched comparison and optional line deltas only if those costs
remain material after sharing snapshots. Measure wall time and peak memory
including conversion and result construction. Use public Ruby values through
[Magnus](https://docs.rs/magnus/0.9.3/magnus/) and
[rb-sys](https://github.com/oxidize-rb/rb-sys/tree/7ade413d4472453c24d0741af53c728f5902cb38).
Keep the Ruby path available for unsupported runtimes and native failures.

## Collector alternatives

| Candidate | Finding |
| --- | --- |
| Public MRI line TracePoint | A callback can record file IDs without requesting Coverage snapshots. The public functions were present in the checked MRI 3.1 through 4.0 headers. Each runtime still requires compile, link, and lifecycle tests. [MRI 3.3.10 header](https://github.com/ruby/ruby/blob/343ea050023cfc0374fdea6fdf625b2f57b716a4/include/ruby/debug.h#L423) |
| Supercov | Uses stdlib Coverage and source probes planned by a Rust engine. Its Ruby 3.3+ support and load hook leave compatibility questions for TestSift. [Pinned source](https://github.com/supercorp-ai/supercov/tree/b1aafa07ce6be3a8697d1a5a7697e5ecb19b014d) |
| rbspy | Samples running stacks. A file can execute entirely between samples, so use it for profiling. [Pinned source](https://github.com/rbspy/rbspy/tree/01bd053ef51d164243411c28d98eb4ac7c224cd3) |

File events alone cannot recover per-example line deltas, historical coverage for
skipped examples, or reads of previously defined constants. Preserve the existing
load and input observers and let SimpleCov retain ownership of its Coverage
session. Validate eval, hooks, process workers, ambiguous concurrency, and
agreement with failures on full runs. Measure YJIT both on and off because line hooks can
invalidate compiled code. [MRI event hook](https://github.com/ruby/ruby/blob/343ea050023cfc0374fdea6fdf625b2f57b716a4/vm_trace.c#L131)
