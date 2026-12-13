# Git Review tests

From the Git Review plugin directory, run `bun test --timeout 12000`.
Use Bun and Chrome or Chromium. Set `CHROME_BIN` to override the browser path.
The test host needs Git at /usr/bin/git. No package installation is required.

To run one case, use `bun test -t "stale index"`.

## What runs

The tests load the plugin's main.js and index.html together in headless Chrome.
They use DOM events to drive the actual controls. Each case gets a temporary
directory and isolated Git configuration. Git operations use the real CLI.
The tests only allow the file transport. Push, fetch and pull work against
temporary local bare repositories. No Git hosting account is needed.

- review.test.mjs exercises changes, filters, staging, initial and partial
  commits, stale state, review hashes, side-by-side patches, history, hotspots,
  pagination, branch actions, conflicts, revision comparison, worktrees and
  remote operations.
- boundaries.test.mjs covers review isolation, selected remotes, upstream
  mapping, failed commits, cancellation, workspace errors and unusual paths.
- worktrees.test.mjs covers branch rename and deletion, adding worktrees on
  new or existing branches, directory requests and refusal to remove unsafe trees.

## Limits

Tako's native bridge is simulated. Workspace, overlay and dismissal tests
check the requests from the plugin. Marks live in the fixture for each case.
The tests do not measure native window layout, physical keyboard focus,
durability across application restarts, credential prompts, remote hosting
or WebKit-specific rendering. They do not calculate line coverage.
