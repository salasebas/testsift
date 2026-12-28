# TestSift

[![CI](https://github.com/salasebas/testsift/actions/workflows/ci.yml/badge.svg?branch=testsift)](https://github.com/salasebas/testsift/actions/workflows/ci.yml?query=branch%3Atestsift)
[![Gem version](https://badge.fury.io/rb/testsift.svg)](https://rubygems.org/gems/testsift)

> [!IMPORTANT]
> TestSift is archived and no longer maintained. Use
> [gitlab-crystalball](https://gitlab.com/gitlab-org/ruby/gems/crystalball) to
> select the RSpec examples that a change affects.
>
> In our tests on RuboCop, Mastodon, and Discourse, TestSift reran every
> example we tested for all nine upstream commits we replayed. A prototype with narrower
> selection detected the same faults as gitlab-crystalball on RuboCop and Mastodon.
> It did not save enough to justify a second tool. Discourse was not part of that
> comparison. See the
> [measurements](https://github.com/salasebas/testsift/blob/ss/resolve-issue-60/benchmark/definition_map/README.md).

Run the RSpec examples affected by your changes.

TestSift records file dependencies for each example. If you edit `lib/cart.rb`,
TestSift reruns examples that recorded it. New, failed, flaky, pending,
and interrupted examples always run.

TestSift also counts previously loaded Ruby files as dependencies.
In suites that load most files up front, [one edit can rerun the whole suite](https://github.com/salasebas/testsift/issues/53).

## Quick start

You need Ruby 3.1 or later and `rspec-core` 3.12 or later in the 3.x series.
Add TestSift to your `Gemfile` and run `bundle install`.

```ruby
gem 'testsift', '~> 0.0.1', group: :test, require: false
```

Start TestSift in `spec/spec_helper.rb` before you load application code.
Make sure every spec loads the helper. If you use SimpleCov, call
`SimpleCov.start` first.

```ruby
require 'testsift'
TestSift.start
```

Add the generated files to `.gitignore`.

```gitignore
testsift.lock
testsift_cache/
testsift_coverage/
testsift_report/
```

Run the suite twice without editing any files.

```sh
bundle exec rspec
bundle exec rspec
```

The first run builds the cache. The second skips passing examples whose
recorded inputs stayed the same. Check the `skipped` count. In 0.0.1,
the [`re-run` count can include skipped examples](https://github.com/salasebas/testsift/pull/45).
Open `testsift_report/index.html` to see which files each example used
and why it ran.

TestSift always runs duplicate examples and caches the rest.
Set `TESTSIFT_FAIL_ON_DUPLICATES=false` to silence the warning.

To record dependencies and detect flaky examples while you run the whole
suite, use this command.

```sh
TESTSIFT_RUN_ALL_EXAMPLES=true bundle exec rspec
```

For parallel runs, use [`parallel_rspec`](COOKBOOK.md#run-parallel-workers).
If a worker sets `TEST_ENV_NUMBER` without `PARALLEL_TEST_GROUPS`, TestSift
warns and disables tracing for that worker. RSpec runs all assigned examples
and leaves the shared cache and reports untouched.

## When selection can miss a test

TestSift can miss file reads in another process and branches that depend
on environment variables. Declare known inputs on an example or group.

```ruby
RSpec.describe Cart, tracks: { files: 'config/prices.yml', env: 'CURRENCY' } do
	it 'applies the local price' do
		expect(Cart.new.total).to eq(50)
	end
end
```

If those inputs affect every example, declare them in `.testsift` at the
project root instead.

```ruby
TestSift.configure do
	track_files 'config/prices.yml'
	track_env 'CURRENCY'
end
```

Run the whole suite after adding a file that loads only at runtime.
Do the same when tests depend on database contents or an external service
that changed. See [selection limits](ARCHITECTURE.md#soundness-model).

## Inspect a decision

After a run, replace the path or example description with one from your suite.

```sh
bundle exec testsift blast-radius lib/cart.rb
bundle exec testsift explain 'applies the local price'
bundle exec testsift explain --not-run 'applies the local price'
```

Use `bundle exec testsift doctor` to check your setup.
See the [configuration recipes](COOKBOOK.md) for Rails, SimpleCov, and
parallel workers.

To reuse results between CI jobs, [cache `testsift_cache/`](docs/CI_RECIPES.md).
If you set `TESTSIFT_REMOTE_CACHE_URI`, call `remote_cache_uri` without
arguments inside `TestSift.configure` in `.testsift`.

## Maintenance

TestSift supports each [Ruby version in CI](.github/workflows/full-matrix.yml)
for at least six months after [Ruby ends support](https://www.ruby-lang.org/en/downloads/branches/).
JRuby follows its own release schedule. The TestSift API can change before 1.0.

TestSift started as a [fork of RSpec Tracer](FORK.md).
[Switch from RSpec Tracer](UPGRADING.md) or see the [changelog](CHANGELOG.md).

[Benchmarks](benchmark/README.md) · [Roadmap](https://github.com/salasebas/testsift/issues/1) · [Contributing](.github/CONTRIBUTING.md) · [MIT license](LICENSE)
