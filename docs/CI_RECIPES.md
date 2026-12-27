# Reuse the TestSift cache in CI

Restore `testsift_cache/` before `bundle exec rspec`. Save the updated
directory after the run. Give each app, Ruby version, operating system,
and test shard a separate cache. Include the lockfile hash so a dependency
upgrade starts a fresh cache.

## GitHub Actions

For a single job with `.ruby-version` and `Gemfile.lock` in Git, add
these steps after checkout and dependency installation. The unique key
lets each run save new results. The prefix restores the last matching cache.

```yaml
- uses: actions/cache@v6
  with:
    path: testsift_cache/
    key: testsift-${{ runner.os }}-${{ hashFiles('.ruby-version', 'Gemfile.lock') }}-${{ github.run_id }}-${{ github.run_attempt }}
    restore-keys: |
      testsift-${{ runner.os }}-${{ hashFiles('.ruby-version', 'Gemfile.lock') }}-
- run: bundle exec rspec
```

See the [Rails fixture workflow](../.github/workflows/example-tracer-cache.yml)
for an example that also saves the report.

## Other CI providers

| Provider | Steps |
| --- | --- |
| CircleCI | Use `restore_cache` before RSpec and `save_cache` after it. Append `{{ .BuildNum }}` to the save key. Restore by prefix. |
| GitLab CI | Add `testsift_cache/` to `cache.paths`. Use `Gemfile.lock` in `cache.key.files` and the platform and Ruby version in `cache.key.prefix`. |
| Buildkite | Set the cache plugin's `path` to `testsift_cache` and include `Gemfile.lock` in `manifest`. |
| Heroku CI | Use the remote cache tasks below in the test setup and teardown scripts. |

## Use a shared directory, S3, or Redis

Use a disposable Git checkout. On a feature branch, the cache tasks can
check out the branch and merge the default branch into it.

1. Set `GIT_DEFAULT_BRANCH` and `GIT_BRANCH` to the default and current branch
   names. Set `CI=true` to allow uploads. For sharded runs, set a distinct
   `TEST_SUITE_ID` per shard for all steps.
2. Choose a location and set `TESTSIFT_REMOTE_CACHE_URI`.

| Location | Example | Requirement |
| --- | --- | --- |
| Shared directory | `file:///mnt/cache/testsift` | A mount shared across jobs |
| S3 | `s3://my-bucket/testsift` | A configured `aws` CLI |
| Redis | `redis://cache:6379/0` | The `redis` gem in your bundle |

In `.testsift`, call `remote_cache_uri` without arguments to read
`TESTSIFT_REMOTE_CACHE_URI`. If you only set the variable, the download
task warns that no backend is configured and the suite runs without a restore.

```ruby
TestSift.configure do
	remote_cache_uri
end
```

Load the tasks in your project's `Rakefile`.

```ruby
spec = Gem::Specification.find_by_name('testsift')
load "#{spec.gem_dir}/lib/testsift/remote_cache/Rakefile"
```

Run these commands as separate CI steps so the job preserves RSpec's exit status.

```sh
bundle exec rake testsift:remote_cache:download
bundle exec rspec
bundle exec rake testsift:remote_cache:upload
```

## Verify a restore

Run the same revision twice. Check the second job's restore log and
`testsift_report/report.json`. If every example ran again, check the
cache key and the reasons in the report. Remote cache failures log a
warning and let the suite proceed.
