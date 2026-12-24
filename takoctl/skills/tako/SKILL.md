---
name: tako
description: Interact with the Tako terminal emulator via MCP tools or takoctl CLI to split panes, run long commands, set status badges, monitor progress, and wait for completion without scraping screen text.
---

# Tako Terminal Integration

Tako is a calmer terminal emulator built for developers and autonomous coding agents.
When running inside a Tako pane, the environment automatically provides:
- `TAKO_SURFACE_ID`: The unique ID of the pane in which the current process is running.
- `TAKO_SOCKET`: The filesystem path to Tako's Unix domain control socket.

All Tako tools and commands automatically use these variables to target the current pane or create child splits linked to it.

> **Pitfall.** `tako` on your PATH is the GUI app, not a command line. The CLI is **`takoctl`**.
> Use `takoctl --help` to see every command. Once Tako is open, CLI access uses the local socket without a login or token.

**First launch after installation.** Open the installed Tako app and wait for its first window before calling the CLI.
For the first `takoctl --json tree` probe, set a 10-second wall-clock timeout in the calling tool.
If the probe times out silently, stop retrying and ask the user to open Tako from Applications and click **Open** if macOS prompts.
macOS can suspend the CLI before it can print anything or handle a timeout of its own.
Resume with one tree probe after the user confirms a Tako window is visible. An immediate `Connection refused` is a different result: check that Tako is running.

---

## Capabilities & Toolset

Tako exposes its capabilities through both a stdio **MCP server** (`takoctl mcp`) and the **`takoctl` CLI**:

| Action | MCP Tool | `takoctl` CLI |
| :--- | :--- | :--- |
| **Inspect layout** | `tako_tree` | `takoctl tree` |
| **Split pane** | `tako_split` | `takoctl split [dir] --child-of self --label <name>` |
| **Run command** | `tako_run` | `takoctl run [--split dir] [--wait] -- PROGRAM ARGS...` |
| **Wait for command** | `tako_wait` | `takoctl wait [--target ID] [--timeout S]` |
| **Last command info** | `tako_last` | `takoctl last [--target ID]` |
| **Search open tabs** | `tako_find` | `takoctl find <query>` |
| **Send notification** | `tako_notify` | `takoctl notify <text> [--title <title>]` |
| **Set status badge** | `tako_status` | `takoctl status set <status> [--text <text>]` |
| **Update progress** | `tako_progress` | `takoctl progress <0-100\|indeterminate\|error\|pause\|clear>` |
| **Ask question** | `tako_ask` | `takoctl ask <question> [--choices C1,C2] [--confirm]` |
| **Open artifact overlay** | `tako_overlay_open` | `takoctl overlay open <file> [--split dir] [--type type]` |
| **Close overlay** | `tako_overlay_close` | `takoctl overlay close [--target ID]` |
| **Overlay status** | `tako_overlay_status` | `takoctl overlay status [--target ID]` |
| **Pane state** | `tako_pane` | `takoctl pane [state\|float\|dock\|maximize\|unmaximize\|minimize\|restore\|set STATE\|move\|takeover]` |
| **Windows** | `tako_window` | `takoctl window [list\|new\|minimize\|restore\|fullscreen\|focus\|frame\|close]` |
| **Settings** | `tako_config` (scope `config`) | `takoctl config [list\|get\|set\|add\|unset\|path\|reload]` |

---

## Core Agent Workflows

### 1. Run Long-Running Work in a Split Pane (Recommended)

Instead of running slow tasks (builds, test suites, linters, dev servers) in your main conversational terminal and scraping screen text:

1. **Set status on your own pane**:
   ```bash
   takoctl status set working --text "Running test suite in split..."
   takoctl progress indeterminate
   ```
   Or via MCP:
   - Call `tako_status(status="working", text="Running test suite in split...")`
   - Call `tako_progress(state="indeterminate")`

2. **Run the program in a child split**:
   ```bash
takoctl run --split right --wait --timeout 300 -- mitts test
   ```
   Or via MCP:
- Call `tako_run(program="mitts", args=["test"], split="right", wait=true, timeout="300s")`

3. **Or split explicitly and wait**:
   ```bash
   # Split right and link as child of self
   CHILD_PANE=$(takoctl split right --child-of self --label "unit-tests")

   # Send command into child pane
takoctl send --target "$CHILD_PANE" "mitts test"

   # Wait for command completion through Tako's OSC 133 integration
   takoctl wait --target "$CHILD_PANE" --timeout 300
   ```
   Or via MCP:
   - `pane = tako_split(direction="right", child_of="self", label="unit-tests")`
   - `result = tako_wait(target=pane.id, timeout="300s")`

4. **Inspect the structured result**:
   Tako records command start, exit code, execution duration, and output cleanly without ANSI noise.
   If not using `--wait`, query the result at any time:
   ```bash
   takoctl last --target "$CHILD_PANE"
   ```
   Or via MCP:
   - `tako_last(target=pane.id)`

5. **Clear status and report**:
   ```bash
   takoctl status set done --text "Tests completed successfully"
   takoctl progress clear
   ```

---

### 2. Status Badges & Progress Indicators

Keep the developer informed of your internal lifecycle without polluting the chat log:

- **Thinking / Planning**:
  `takoctl status set working --text "Analyzing codebase"`
- **Waiting for external response**:
  `takoctl status set waiting_for_input --text "Waiting for test runner"`
- **Approval needed**:
  `takoctl status set needs_approval --text "Confirm destructive migration"`
- **Finished turn**:
  `takoctl status set done --text "Task complete"`
- **Clear status**:
  `takoctl status clear`

Progress shows in the tab, the dock icon and the window (never as a line over the terminal):
- `takoctl progress 25` (25% complete)
- `takoctl progress indeterminate` (running with unknown duration)
- `takoctl progress pause` (paused)
- `takoctl progress error` (operation failed)
- `takoctl progress clear` (remove progress bar)

---

### 3. Interactive Prompts (`takoctl ask`)

When you need immediate user input, choice, or confirmation without relying on chat turn switches:
```bash
# Yes/No confirmation
takoctl ask "Deploy migration to staging?" --confirm

# Multiple choice
takoctl ask "Select test environment" --choices "local,staging,production"

# Free text with placeholder
takoctl ask "Enter API endpoint" --placeholder "https://api.example.com"
```
Or via MCP:
`tako_ask(message="Deploy migration to staging?", confirm=true)`

The prompt appears natively in the pane header and notification center, returning the typed response or choice to stdout.

---

### 4. Hierarchical Subagent Panes

When delegating tasks to subagents:
```bash
# Create a child pane grouped under the current agent
CHILD_ID=$(takoctl split right --child-of self --label "Researcher")

# Focus child pane if needed
takoctl focus --target "$CHILD_ID"
```
The child pane is linked in the session tree and sidebar. The parent pane's status indicator automatically summarizes the health of its child panes.

---

### 5. In-Terminal Artifact & Document Overlays (D1)

Display interactive HTML, Markdown, unified diffs, diagrams/images, or PDFs directly inside Tako without opening external browser windows:

```bash
# Open a generated report or test output beside your working terminal
takoctl overlay open target/criterion/report/index.html --split right

# Preview an artifact markdown document over the current pane
takoctl overlay open docs/architecture.md

# Inspect unified git diffs with theme syntax highlighting
takoctl overlay open changes.diff --type diff

# Check overlay status or close when done
takoctl overlay status
takoctl overlay close
```

Or via MCP:
- `tako_overlay_open(file="target/report.html", split="right")`
- `tako_overlay_status()`
- `tako_overlay_close()`

Overlays run in a strict, sandboxed WebKit environment restricted to the pane's working directory, inherit Tako's theme colors via CSS variables, and automatically reload when the underlying file is rewritten.

**Asking for structured input with a form.** Write an HTML file with a plain `<form action="tako-submit:">` (method GET, the default; no script runs in overlays) and open it with `--wait`. The command returns when the person submits: each field as a `name=value` line in the form's order, a line per value for checkboxes that share a name, and the pressed button's own `name=value`. Closing the overlay unsent, or `--timeout`, fails the command.

```bash
cat > deploy.html <<'HTML'
<h1>Deploy to production?</h1>
<form action="tako-submit:">
  <input name="note" placeholder="Note for the log">
  <label><input type="checkbox" name="notify" value="team" checked> Tell the team</label>
  <button name="action" value="cancel">Cancel</button>
  <button name="action" value="deploy">Deploy</button>
</form>
HTML
takoctl overlay open deploy.html --wait --timeout 10m   # -> note=...  notify=team  action=deploy
```

---

### 6. Finding the Other Agents

`takoctl --json tree` lists every window, tab and pane with its `id`, `title`, `cwd`, `workspace` and `program`:

```bash
takoctl --json tree
```
Tell the agents apart by `program` (`claude`, `codex`, `agy`/`gemini`), then by `title` and `cwd`.
`program` can be `null` (Codex has shown up that way). In that case read the pane: `takoctl text --target <id>`
and look for the agent's own prompt or banner. Never guess a pane from the directory alone: two agents often
share one.

---

### 7. Naming and Grouping Panes

Give every agent pane a stable name so the others can find it, and put related panes in a workspace:

```bash
takoctl title "<project> · <agent>" --target <id>     # e.g. "Legal · Codex"; empty text restores the program's title
takoctl workspace create "Legal" --root ~/work/legal
takoctl workspace assign <pane-id> --workspace "Legal"   # the id from tree --json; an unknown id is refused
takoctl workspace list
```

---

### 8. Messaging Another Agent's Pane

```bash
takoctl send --target <id> "one line of task text"          # types it and presses Return
takoctl send --target <id> --no-enter "draft, not sent"     # types without Return (check `takoctl --help` for flags)
takoctl key  --target <id> ctrl+c                           # a key chord
takoctl text --target <id>                                  # read the reply on the screen
```
Rules: show the user the exact text before you type it into another agent's prompt; one request per message;
do not type into a pane the user is working in (`takoctl input status --target <id>` says whether it is locked).
Wait for the other agent with `takoctl status --target <id>` (`working` → `done`) instead of polling its screen.

---

### 9. Pane States, Windows and Settings

A pane sits on its tab's grid (`tiled`), floats over it (`floating`), fills the tab (`maximized`) or waits on
the shelf (`minimized`). Open one straight into a state, or change it later; the process keeps running:

```bash
takoctl split right --state floating                      # a floating helper beside you
takoctl run --state minimized -- tail -f build.log        # a log on the shelf until needed
takoctl pane minimize --target <id> --no-select           # leave the keyboard where it is
takoctl pane restore --target <id>                        # back exactly as it was
takoctl pane move --target <id> --window new              # out into a window of its own
takoctl pane move --target <id> --into <other> --split right  # into <other>'s tab, beside it
takoctl pane takeover --target <id>                       # type into the session that the pane only watches or has lost
takoctl window new --state maximized --frame 0,0,1280,800 # a window of its own
takoctl window fullscreen on                              # and on/off/toggle, minimize, restore, focus
```

Settings live in the user's config file; `config` reads and writes it the way Settings does and reloads:

```bash
takoctl config get font-size theme
takoctl config set font-size=14 cursor-style=bar          # refused if Settings would refuse it
takoctl config add keybind=cmd+k=clear_screen             # repeatable keys: keybind, palette, ...
takoctl config unset font-size                            # back to the default
```

Change the user's settings only when they asked for it. Over MCP, `tako_config` needs the `config` scope,
which is never on by default.

---

### 10. Every Command

All commands work from any pane; nothing needs approval. Run `takoctl --help` for the full flags.

| Area | Commands |
| :--- | :--- |
| Look | `tree`, `text`, `last`, `find`, `history`, `screenshot`, `events`, `diagnose` |
| Type | `send`, `type`, `key`, `broadcast`, `input lock/unlock/takeover/handback/status/log`, `activity` |
| Panes | `tab-new`, `split`, `focus`, `close`, `title`, `collapse`, `expand`, `run`, `wait`, `pane` |
| Windows | `window list/new/state/minimize/restore/fullscreen/focus/frame/close` |
| Settings | `config list/get/set/add/unset/path/reload`, `theme ...` |
| Workspaces | `workspace list/current/switch/create/delete/assign`, `layout apply/save/status` |
| Signal | `notify`, `status`, `progress`, `ask`, `dialog` |
| Display | `overlay open/close/status/reload`, `review open/close/diff/comment/send` |
| Setup | `hooks list/status/install`, `skills list/status/install [--all]`, `resume`, `triggers`, `session`, `mcp` |
