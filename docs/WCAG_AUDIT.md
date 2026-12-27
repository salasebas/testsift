# Check the HTML report for accessibility

TestSift targets WCAG 2.1 AA. Check markup and style changes before merging.
New violations block the merge.

1. Generate `testsift_report/index.html` with a traced RSpec run.
2. With Node.js and Chrome installed, run `task docs:wcag` at the repository root.
3. Tab through every control. Check focus visibility, tab order, and keyboard
   activation, including search and sortable headers.
4. Use a screen reader to check the title, heading order, and table headers.
   Confirm that each status has a text label.
5. Zoom to 200% and check for clipped text and inaccessible controls.

The May 4, 2026 audit found no automated violations with axe-core 4.11.4
and Chrome 147. It covered the `wcag2aa` and `wcag21aa` tags.
Manual checks still apply. Report failures with the rule, browser, and
screen reader you used.
