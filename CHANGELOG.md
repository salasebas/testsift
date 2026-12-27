# Changelog

All notable changes to TestSift. release-please writes each entry from
the Conventional Commit messages merged since the previous release.

## [0.1.0](https://github.com/salasebas/testsift/compare/v0.0.1...v0.1.0) (2026-12-27)


### ⚠ BREAKING CHANGES

* remove the reports_s3_path and use_local_aws shims that read unpublished TESTSIFT_ variables ([#46](https://github.com/salasebas/testsift/issues/46))

### Features

* **benchmark:** compare TestSift and rspec-tracer against matched RSpec runs ([#52](https://github.com/salasebas/testsift/issues/52)) ([f5e7f3a](https://github.com/salasebas/testsift/commit/f5e7f3a57e07711e9870999d2bb4329fcebc3e45)), refs [#31](https://github.com/salasebas/testsift/issues/31)


### Bug Fixes

* explain how to enable the remote cache from CI ([#71](https://github.com/salasebas/testsift/issues/71)) ([88c282c](https://github.com/salasebas/testsift/commit/88c282c72972605bdbbc71b50c1b49ce627d65fe))
* prevent uncoordinated RSpec workers from overwriting the shared cache ([#72](https://github.com/salasebas/testsift/issues/72)) ([fedb8f3](https://github.com/salasebas/testsift/commit/fedb8f3e6c612bc69cede185beaed868fb3253cc))
* report 0 re-run on warm runs instead of counting cached examples ([#45](https://github.com/salasebas/testsift/issues/45)) ([68f3ec5](https://github.com/salasebas/testsift/commit/68f3ec5256d91565cdc64456888e0dfaea29fc8b))
* report unknown .testsift methods without overflowing the stack ([#70](https://github.com/salasebas/testsift/issues/70)) ([b291c72](https://github.com/salasebas/testsift/commit/b291c72c1423b1d317e77a5666b1025f8c5691d4))
* run duplicate RSpec examples and cache the rest of the suite ([#73](https://github.com/salasebas/testsift/issues/73)) ([904ccff](https://github.com/salasebas/testsift/commit/904ccff751c58154299463076228144a3a2b12a9))
* update HTML reporter dependencies and support patched SimpleCov ([#68](https://github.com/salasebas/testsift/issues/68)) ([bbd7517](https://github.com/salasebas/testsift/commit/bbd7517f42e9d2ef725c2dffa8250aa5e6771e95))


### Code Refactoring

* remove the reports_s3_path and use_local_aws shims that read unpublished TESTSIFT_ variables ([#46](https://github.com/salasebas/testsift/issues/46)) ([2e53b2a](https://github.com/salasebas/testsift/commit/2e53b2accc30167cce0b734848f73e53ddf63f6a))

## 0.0.1 (2026-11-09)


### Features

* ship TestSift as its own gem, released by release-please ([04ced03](https://github.com/salasebas/testsift/commit/04ced03513b6c67379c1c50f06cef834590ccffd))


### Performance Improvements

* cut Ruby recorder costs at scale and fix SQLite red-run persistence ([#32](https://github.com/salasebas/testsift/issues/32)) ([1793288](https://github.com/salasebas/testsift/commit/1793288ddaba25bf18cbf658c6a9ac1de50f3853))
* identify real Coverage costs before a Rust port ([e225fbf](https://github.com/salasebas/testsift/commit/e225fbf240f9828e922aa48f8fd59632dfeab4b0))

## [Upstream history](docs/upstream/CHANGELOG.md)

TestSift started from RSpec Tracer `v2.0.0.rc.1`. Upstream releases up to
that point are preserved in [docs/upstream/CHANGELOG.md](docs/upstream/CHANGELOG.md).
