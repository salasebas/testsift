# Switch from RSpec Tracer to TestSift

If you use RSpec Tracer 1.x, review the [upstream upgrade guide](docs/upstream/UPGRADING.md)
for changes since 1.x.

1. Replace `rspec-tracer` in your `Gemfile` with [TestSift](README.md#quick-start).
2. Rename `.rspec-tracer` to `.testsift`. Replace `RSpecTracer` with `TestSift`
   in the configuration and spec helpers.
3. Change `require 'rspec_tracer'` to `require 'testsift'`.
   For Rails, change `rspec_tracer/rails` to `testsift/rails`.
4. Rename the `rspec-tracer` command to `testsift` and the Rake task prefix
   `rspec_tracer:remote_cache:` to `testsift:remote_cache:`.
5. Rename `RSPEC_TRACER_*` variables to `TESTSIFT_*`.
   Replace the [legacy S3 options](#legacy-s3-options) separately.
6. Update `.gitignore` and [CI cache keys](docs/CI_RECIPES.md) for the new
   paths. Use a separate S3 prefix during the transition.
7. Run `bundle install` and `bundle exec rspec`. TestSift builds a new cache
   on the first run.

## Legacy S3 options

Replace `reports_s3_path 's3://bucket/prefix'` with
`remote_cache_uri 's3://bucket/prefix'`. If CI sets `RSPEC_TRACER_REPORTS_S3_PATH`,
rename it to `TESTSIFT_REMOTE_CACHE_URI` and call `remote_cache_uri` in `.testsift`.

For LocalStack, replace `use_local_aws true` or `RSPEC_TRACER_USE_LOCAL_AWS`
with an explicit backend.

```ruby
TestSift.configure do
	remote_cache_backend :s3, bucket: 'bucket', prefix: 'prefix', local: true
end
```
