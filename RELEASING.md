# Publish TestSift

[Release Please](.github/workflows/release.yml) updates the release PR after
merges to `testsift`. It owns `TestSift::VERSION`, `CHANGELOG.md`, and the
[manifest](.release-please-manifest.json).

## Check the release PR

1. Compare the proposed version with the [version rules](release-please-config.json).
   Before 1.0, fixes, performance changes, and features bump the patch.
   Breaking changes bump the minor. Use stable tags of the form `vX.Y.Z`.
2. Approve pending workflow runs on the bot's PR. Wait for CI, the title
   check, and CodeQL to pass.
3. Check out the release branch. Run `task release:preflight` and review
   the flagged items.
4. Run `task release:verify`. This installs the built gem in isolation and
   checks the CLI and two consecutive fixture runs.

## Publish and verify

1. Merge the release PR. Release Please creates the tag and GitHub release.
2. If prompted, approve the `rubygems` deployment. The publish job verifies
   the tagged gem before it pushes to RubyGems.
3. Confirm the version on [RubyGems](https://rubygems.org/gems/testsift)
   matches the [GitHub release](https://github.com/salasebas/testsift/releases)
   and the [changelog](CHANGELOG.md).

## Retry a failed publish

Check RubyGems first. If the version exists, the upload succeeded.
For a temporary failure, rerun the failed job in **Actions**.

If you fixed the workflow, merge the fix first. Use the existing tag
in place of `vX.Y.Z` to retry with the updated workflow.

```sh
gh workflow run release.yml --ref testsift -f tag=vX.Y.Z
```
