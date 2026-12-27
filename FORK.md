# TestSift origins

TestSift forked [RSpec Tracer v2.0.0.rc.1](https://github.com/avmnu-sng/rspec-tracer/tree/f13851f7b3393aaafa7c7df088c1605747f07ce5)
on November 3, 2026. The [MIT license](LICENSE) retains both copyright notices.

Development continues on `testsift`. The `main` branch preserves the upstream
checkout. TestSift publishes [its own gem](https://rubygems.org/gems/testsift)
with independent versions starting at `0.0.1`.

The [original documents](docs/upstream/) and early [benchmarks](benchmark/README.md)
use the RSpec Tracer names. The [migration guide](UPGRADING.md) lists the replacements.

The fork fixed [SQLite persistence after failures](https://github.com/salasebas/testsift/issues/4)
and [empty RSpec runs](https://github.com/salasebas/testsift/issues/21).
See the [original inventory](https://github.com/salasebas/testsift/blob/1793288ddaba25bf18cbf658c6a9ac1de50f3853/docs/UPSTREAM_INVENTORY.md)
for the decisions at the fork and the [roadmap](https://github.com/salasebas/testsift/issues/1)
for planned work.
