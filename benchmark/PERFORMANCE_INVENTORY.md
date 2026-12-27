# TestSift optimization inventory

This inventory describes candidates for the imported engine at
`f13851f7b3393aaafa7c7df088c1605747f07ce5`.

| Cost | Experiment |
| --- | --- |
| `Coverage.peek_result` builds a process-wide result for each call | Reuse the adapter snapshot for the loaded-file tracker. Verify call counts and use full-suite failure runs to check selection. |
| Normalization and delta scans traverse the same arrays | Compare a fused Ruby pass with a batched native pass. Check nil counters, new files, and per-example line deltas. |
| Attribution repeats path, filter, and loaded-set work | Share per-run decisions where allowed. Check late loads, changed files, and I/O dependencies. |
| Warm runs decode cache objects and rebuild the graph | Profile model decoding, graph reconstruction, and reverse lookup separately on a large suite. |
| Finalization builds cache and report payloads | Measure payload construction separately from encoding and writes. Compare equivalent JSON, MessagePack, and SQLite workloads. |
| Parallel workers boot separately and wait for the merge | Time the complete command through worker exit. Verify the merged cache contains all examples. |
| Warm empty runs still start Ruby, Bundler, and RSpec | Measure discovery with the unwrapped dry-run control. A pre-discovery selector would require a complete manifest and conservative fallback. |

The fixtures leave remote restores unmeasured. Ruby object counts and peak RSS
measure different costs.

The proposed gate for trying a native consumer was a target taking at least
10% of complete instrumented wall time or dominating peak memory on a
representative project. The proposed adoption gate was at least 10% lower median
wall time including conversion and initialization, with no worse p95 or peak
memory. Require equivalent selection, reports, and cache fields, plus working
Ruby fallback. These were experiment criteria for the imported engine.
