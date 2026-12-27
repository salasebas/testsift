# Configure TestSift

[Install TestSift](README.md#quick-start) first. Put configuration blocks in
`.testsift` at the project root.

## Use Rails

Start TestSift in `spec/rails_helper.rb` before you load `config/environment`.
If the helper already starts TestSift through `spec_helper`, start it only once.

```ruby
require 'testsift'
TestSift.start

require_relative '../config/environment'
require 'rspec/rails'
```

To rerun every example when a view, locale, fixture, factory, helper,
schema, or configuration file changes, use the [Rails preset](lib/testsift/rails/preset.rb).

```ruby
TestSift.configure do
	track_rails_defaults
end
```

To track views by render events and the schema by SQL events, replace
the block with this one.

```ruby
TestSift.configure do
	track_rails_defaults except: [:views, :schema]
	track_ar_schema_notifications
end
```

Use the full preset if your server renders views on another thread.
SQL from transactions or cleanup hooks can make every example depend on
the schema. Eager loading can also make a single Ruby edit rerun the
whole suite. See [how TestSift assigns inputs](ARCHITECTURE.md#soundness-model).

## Use SimpleCov

Start SimpleCov before TestSift. Configure branch coverage in SimpleCov
when it owns the Ruby coverage session.

```ruby
require 'simplecov'
SimpleCov.start do
	enable_coverage :branch
end

require 'testsift'
TestSift.start
```

Without SimpleCov, set `coverage_modes [:lines, :branches]` in
`TestSift.configure` to collect branch counts. TestSift's coverage JSON
stores line counts. Run the full suite for coverage measured entirely
on the current revision.

## Track files and environment variables

Use `tracks:` on the smallest group that needs the inputs.
Nested groups add their own declarations to those of their parents.

```ruby
RSpec.describe Checkout, tracks: { files: 'config/rates/*.yml' } do
	context 'with discounts', tracks: { env: ['REGION', 'DISCOUNT_CODE'] } do
		it 'applies the regional discount' do
			expect(Checkout.new.discount).to eq(10)
		end
	end
end
```

Use literal names for variables that can disappear. A pattern such as
`REGION_*` matches only names present when TestSift expands it.
TestSift treats a missing variable and an empty string as equal.

## Run parallel workers

With `parallel_tests` in your bundle, run `bundle exec parallel_rspec`.
Workers save separate results. One worker merges the cache and reports.
If a run stops early, wait for all workers to exit before you remove a
stale `testsift.lock`.

For separate CI jobs, [give each shard its own cache](docs/CI_RECIPES.md).
For multiple apps in one checkout, set a distinct `cache_dir` for each app.

## Choose a local cache format

TestSift writes JSON by default. Add the corresponding gem to the test
group and choose one setting inside `TestSift.configure`.

| Format | Gem | Setting |
| --- | --- | --- |
| SQLite | `sqlite3` | `storage_backend :sqlite` |
| Compressed MessagePack | `msgpack` | `storage_backend :json, serializer: :msgpack` |

JRuby falls back to JSON for SQLite. To try SQLite for one run,
use `TESTSIFT_STORAGE=sqlite bundle exec rspec`.

## Investigate unexpected results

| Goal | Command |
| --- | --- |
| Check configuration and dependencies | `bundle exec testsift doctor` |
| Inspect the cache | `bundle exec testsift cache:info` |
| See which examples depend on a file | `bundle exec testsift blast-radius lib/cart.rb --json` |
| Open the report | `bundle exec testsift report:open` |
| Delete the local cache, coverage, and reports | `bundle exec testsift cache:clear` |

To investigate a flaky example, run the same revision repeatedly with
`TESTSIFT_RUN_ALL_EXAMPLES=true`. Open **Flaky Examples** in the report.
TestSift flags an example that passes after a failure. A code fix between
runs can produce the same pattern.
