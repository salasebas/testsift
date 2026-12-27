# Contribute to TestSift

Branch from `testsift`. Use the Ruby version in [`.ruby-version`](../.ruby-version).
Install [Task](https://taskfile.dev/), Python 3, and Node.js. Then run these
commands from the repository root.

```sh
task install:tools
task reporters:html:install
task check
```

Use `task --list` for available commands. See the [test guide](../spec/README.md)
for individual suites.

## Open a pull request

1. Keep the change focused. Add a regression test for a fix. Document public
   behavior in the [README](../README.md) and public methods in YARD.
2. Run the checks below. For performance changes, include
   [benchmark results](../benchmark/README.md) from `task benchmark:full`.
3. Target `testsift`. Use a [Conventional Commit](https://www.conventionalcommits.org/)
   title such as `fix: rerun examples after a schema change`. The title
   becomes the squash commit message.
4. Explain the problem and how you verified the change. Report any checks
   you could not run or that failed.

```sh
task check
task lint:all
task docs:leak-check
task check:bundle
task security:bundle-audit
task security:trivy
task test:property
task test:mutation:smoke
task test:dogfood
```

Use `task ci` for the full local pipeline. For documentation changes,
run `task docs:yard:check`. For HTML changes, follow the
[reporter build guide](../lib/testsift/reporters/html/README.md).

[Release Please](../RELEASING.md) updates the version and changelog.
Leave both files to the release PR.

Contributions follow the [code of conduct](CODE_OF_CONDUCT.md)
and use the [MIT license](../LICENSE).
