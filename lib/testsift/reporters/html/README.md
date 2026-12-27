# Update the HTML report

1. Run `task reporters:html:install` at the repository root.
2. Edit the Preact code in `src/`. [HtmlReporter](../html_reporter.rb) inserts
   the data and fallback tables. The frontend removes the tables on mount.
3. Run `task lint:node` and `task reporters:html:build`.
4. Check the [reporter spec](../../../../spec/reporters/html_reporter_spec.rb)
   against the generated HTML. For markup or style changes, run the
   [accessibility checks](../../../../docs/WCAG_AUDIT.md).
5. Commit `dist/` with the source changes. CI runs `task reporters:html:check`
   to detect a stale bundle.
