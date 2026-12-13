# Writing plugins for Tako on macOS

[Build your first panel](../README.md#write-a-plugin) with two files.
Choose a web panel for custom HTML and JavaScript, a native panel for a
widget tree, a terminal launcher for an interactive program, or a sidebar
manifest for a layout. A web panel runs inside Tako's WebKit view. Its page
cannot fetch external scripts or navigate to a website.

## Web SDK 1.0

Use a directory with a v2 web manifest and index.html. See the bundled
examples in ssh-manager and docker-manager. Choose their names
from the command palette. The manifest version describes the file format.
`tako.version` identifies the JavaScript bridge.

| Permission in manifest | API |
| --- | --- |
| Built in | `await tako.cwd()` returns the pane's local directory or an empty string. |
| Canvas panel | `await tako.expand()`, `await tako.restore()` and `await tako.dismiss()` control the current card. Restore reverses a maximization requested by that card. |
| Built in | `await tako.digest(text)` returns Base64 SHA-256. `await tako.marks()` and `await tako.mark(key, true)` read and update plugin-wide marks. Pass false to remove a mark. |
| `programs` | `await tako.exec(key)` runs a fixed argument list. `await tako.spawn(key)` streams lines through window events. `await tako.stop()` stops the child. |
| `"exec": {"git": "/usr/bin/git"}` | `await tako.exec("git", ["status", "--short"])` returns stdout, stderr and exitCode. |
| `"workspaces": true` | `await tako.workspaces()` returns id, name and active. `await tako.switchWorkspace(id)` selects a workspace. |
| `"openDirectory": true` | `await tako.openDirectory(path)` asks to open an absolute directory in a new tab and returns false on cancellation. |
| `"sessions": true` | `await tako.sessions()` returns terminal panes across windows with id, title, cwd, status, detail, unread, exited and optional progress. |
| `"sessions": true` | `const unsubscribe = tako.on("sessions.changed", rows => render(rows))` delivers an initial snapshot and checks for changes every 1.5 seconds while mounted. Short states can be missed. Call `unsubscribe()` to stop. |
| `"focus": true` | `await tako.focus(id)` switches to a terminal and closes a full overlay that requested focus. |
| `"indicators": ["tab", "sidebar"]` | `await tako.indicator("tab", "3 active")` publishes plain text in the current window. Use an empty string to clear. Tab prefixes allow 12 characters, sidebar labels 64. Unmounting clears both. |
| `"terminal": {"ssh": "/usr/bin/ssh"}` | `await tako.terminal("ssh", ["--", "my-host"])` asks before opening a new tab with an argument vector. Cancel returns false. |

Keep permissions under `permissions`. Only grant access to trusted code.
The SSH example reads literal Host entries from ~/.ssh/config, skips patterns
and does not expand Include files. Use quick connect for other aliases.
Docker uses the current Docker CLI context. Check the context before confirming
a container action.
The sidebar layout format below remains declarative and runs no script.

## Optional command palette actions

Web plugins can declare terminal actions in manifest.json. The SSH example uses

```json
{
  "permissions": { "terminal": { "ssh": "/usr/bin/ssh" } },
  "palette": [
    { "title": "SSH {mark}", "terminal": "ssh", "args": ["--", "{mark}"] }
  ]
}
```

Call `await tako.mark(name, true)` to add a favorite or pass false to remove it.
Tako replaces a whole argument equal to `{mark}` with the saved value as a single
argument. Omit the placeholder from both title and arguments for a fixed action.
The palette lists up to 256 actions per enabled plugin. Use a dedicated set
of marks for these plugins, since every mark is eligible. Commands remain
available with the panel closed. Opening a tab always requires confirmation.

SSH Manager keeps host rows in config order when stars change. New connection
and Edit save local profiles in Tako. Editing a config alias overrides its
card only. Reset to config removes that override. Blank user and port use
OpenSSH defaults. No passwords are stored. Profiles and stars are shared
between windows of this installation.

For editable favorites, set `"savedItems": true` on a marked palette action.
Use `tako.savedItems()`, `tako.saveItem({id,title,fields,marked,args})` and
`tako.removeItem(id)`. Each returns the current array. Fields are string
pairs. Saved entries supply their own argument array and use the same
terminal permission and confirmation as the original action.

### Running plugin tests

Run `bun test` inside any plugin directory. From the repository root,
`bun test ./plugins ./examples/git-review --timeout 12000` selects all seven
packages. From a downloaded examples directory use `bun test --timeout 12000`.

File Tree and System Monitor exercise the same JavaScript render functions
the host loads. The two sidebar packages check their declarative manifests.
Docker Manager runs the actual page in headless Chrome against simulated CLI
responses. It never contacts a daemon. Git Review uses temporary repositories
and the local Git binary. See its tests/README.md for the isolation details.

### Testing SSH Manager

Run `bun test plugins/ssh-manager/tests/ssh-manager.test.mjs` from the repository
root or `bun test` inside the plugin directory.
Use Bun and Chrome (set `CHROME_BIN` for a custom executable).
The test runs the plugin HTML in a temporary browser profile with a simulated
Tako bridge. It checks the rendered cards and requests sent to the bridge.
It never launches Tako or SSH and does not use the user's SSH configuration.

## Session sidebar layouts

Choose **Sidebar Focus Queue**, **Sidebar Folders** or **Sidebar Default** in the
command palette. The Session sidebar menu in Plugins: Manage and the context menu
on empty sidebar space control the same persistent choice for all windows.
Default uses your normal desktop settings.

Create `~/.config/tako/plugins/my-list/manifest.json` and select **Sidebar My List**.
Changes reload while Tako runs. A missing or invalid layout falls back to desktop
settings until the file is valid again. Use a unique directory matching the id.

```json
{
  "apiVersion": 2, "source": "sidebar", "id": "my-list", "name": "My List",
  "sidebar": {
    "groupBy": "status", "style": "compact", "textSize": "default",
    "secondaryText": "strong", "accent": "#20BAAE", "gap": 4, "radius": 6,
    "order": ["waiting", "running", "done", "quiet"],
    "labels": { "waiting": "Check first" }
  }
}
```

Only `groupBy` is required inside `sidebar`. Choose `workspace`, `directory` (the
parent session's working directory), or `status`. Only status uses order and labels.
Unlisted groups follow in default order. Session children always follow their parent.
Style accepts classic, minimal or compact. Text sizes are small, default and large.
Secondary text accepts soft, default or strong. Accent tints the selected session.
Gap (0–10) and radius (0–16) are integer points on session rows.
Sidebar layouts load data only. Tako handles effects, keyboard navigation and
actions. No JS entry point, terminal process or command permissions are needed.

## Panels

Open Command Palette (default ⇧⌘P) and choose File Tree, Git Review, SSH Manager,
Docker Manager, System Monitor or Plugins: Manage.
No new shell, permanent launcher or CLI flag is required. The panel belongs to the focused pane.
Switch panes or change directory to change its data. Pin to keep inspecting that pane while
working in a sibling. Close hides the panel. Disable removes its command for this pane.
Drag the header to move a panel or use its float and dock controls.
On the desktop each plugin opens as a canvas card without a shell. Drag, resize, move to
another tab, minimize, maximize and close it with the standard terminal controls. Right-click
the header for Pin Directory or Unpin Directory and Reload Plugins.
The window layout restores the cards. Panel: Hide All closes all plugin cards in this tab.

Use Plugins: Manage → Open in for each panel. The saved choice overrides the package
presentation field on subsequent opens. Supported values are automatic, left, right,
top, bottom, floating and overlay. Overlay covers the canvas while keeping the sidebar.
Terminal launchers still use a real split. For web panels, optional module "main.js"
loads before index.html and is included in the approved package hash. Expand and restore
with tako.expand() and tako.restore(). Use tako.dismiss() to close the card.
Git Review stores reviewed patch digests locally, independently for staged and working
changes. Refresh to recheck the list after external edits. No marks are written to Git.

### Branches and worktrees

Use Branch → Rename to rename a local branch. Delete only accepts branches merged
into the current HEAD and uses Git's non-force deletion. A branch checked out
elsewhere offers View worktree. New worktree beside a free branch uses that branch.

Worktrees → New worktree creates a branch from HEAD in the directory you choose.
Review changes the plugin's working directory. Open tab asks Tako to start the
default shell in that directory. Remove keeps the branch and refuses selected,
original, main, locked or dirty worktrees, including ignored files.

Web plugins can request `"openDirectory": true` in permissions. Calling
`await tako.openDirectory(absolutePath)` prompts before opening a local directory
in a new tab. Cancel returns false. This API accepts no program or shell command.

## Leader shortcuts

With the cursor in a terminal, tap the same Shift key twice, then press a letter.
E toggles Explorer (File Tree), M Monitor, G then R Git Review.
Repeat a panel command to close just that panel. A dot marks an open panel in the hints.
Terminal launchers create a new split each time and never kill an existing process.
F, S and D remain aliases for E, V and H respectively.
A manages plugins, P opens the palette, X hides panels, V splits right, H splits down,
T opens a tab and Z toggles zoom. Escape cancels. The hint resets after three seconds.
Use Settings → Keyboard Shortcuts → Leader Key or `takoctl config shortcut set leader ctrl+b`.
Presets include cmd+semicolon, ctrl+b, ctrl+space, cmd+k, double-command, double-shift,
double-shift-space and off. Tap the same modifier twice within 450 ms, releasing it each
time. The Space preset waits for Space only after two Shift taps. All other typing is
forwarded immediately while waiting for Space. Plain Space alone is never a prefix.
The hint delay (0–1000 ms) and timeout (2–10 seconds) are separate settings.
Command-K takes priority over sidebar search when the terminal has keyboard focus.
macOS input source shortcuts may consume Control-Space before it reaches the app.
Use a prefix with Command, Control or Option. Override sequences with
`keybind = leader>g>d=plugin:docker-manager` or remove a sequence using `keybind = leader>f=unbind`.
Plugin manifests may request a free sequence with `"leader":"g>d"` (one to four ASCII letters).
Explicit configuration takes precedence. Sequence actions also accept supported terminal bindings.

Acceptance: browse a project, expand a folder, open a Markdown, image or PDF preview, inspect
changed paths and a diff, reveal a linked checkout, then switch focus and return. A missing
repository or a broken script must leave the terminal usable. No plugin runs on a frame timer.

## Local development

Copy a folder from plugins/ into ~/.config/tako/plugins/ under a unique name. Give it a matching
manifest.json id (ASCII letters, digits, dot, hyphen or underscore), name, apiVersion 1 and one
source: files, changes, worktrees or system. Use Plugins: Manage to explicitly enable local
plugins for the current terminal. Use only trusted code. JavaScriptCore here is not a resource
sandbox. A script runs on a background thread and must return promptly.

Tako watches the plugin directory, package directories, manifest.json and entry files.
Saving in place and replacing files both update the catalog after a short pause. New
packages appear in an open manager without a restart. Removed packages disappear,
and their open cards wait for the files to return. Previously enabled v1 views refresh
automatically. A changed v2 manifest or entry file requires enabling the new version.
Running terminal programs keep their current process until the user exits them.

main.js defines function render(snapshot) returning an array of {index, label, detail}.
snapshot contains branch and entries. Each entry has name, kind and status. Index identifies
an original entry. The native host resolves actions from that entry, never from a script path.
Scripts receive no shell, terminal text, network API or filesystem handle. No HTML or web
navigation is involved. Local paths only. This first API supports native lists, not arbitrary
web pages. Changes are read on open, directory change or refresh. Git operations are read-only.

System Monitor uses the system source. Its render(sample) receives local CPU percent,
estimated memory and total in bytes, and rx/tx bytes per second over active enN interfaces.
CPU and network may be absent until two samples are available. Memory counts internal
pages minus purgeable pages, plus wired and compressor pages. Network excludes tunnel and
loopback interfaces. Return one to twelve cards with unique id, label, text, tint, optional
numeric value and positive scale. The chart retains 60 readings at roughly one per second.
Pause or hiding the window stops collection. Resume starts a fresh series.
New v1 sources and new native widget types require a host app build.

## API 2 · trusted local extensions

The same plugin folder supports three more sources. Example manifest for a native panel:

    {"id":"host","name":"Host Name","apiVersion":2,"source":"native",
     "programs":{"name":["/bin/hostname"]}}

Save this as main.js beside the manifest:

    function render({action,result}) {
      if (action !== "result") return {widgets:[],exec:"name"};
      return {widgets:[{type:"text",text:result.output.trim()},
                       {type:"button",text:"Again",action:"refresh"}]};
    }

Local v2 plugins start disabled. Open Plugins: Manage, inspect the programs and enable the
plugin for this pane. Changes to the manifest or entry file require enabling again after
reload. Trust also covers external programs and scripts referenced by them. Those run as your
user, without an OS sandbox. No argument substitution: supply absolute executable paths and
literal arguments in programs. The working directory is the local pane directory, defaulting
to home. No remote execution is inferred from SSH.

* native: main.js renders {widgets,exec?,after?} from {cwd,action,result?}. Actions are open,
  button action strings, result (status and combined output), or tick after a delay in ms
  (minimum 500). After a result use after, not a direct exec loop. Supported types are
  heading, caption, text, code, divider, progress (value 0–1), button, row and column (children).
* web: self-contained index.html with inline CSS and JS. No external resources. The disposable
  WKWebView provides promises tako.cwd(), tako.exec(key), tako.spawn(key) and tako.stop().
  Listen on window for stdout (event.detail, UTF-8, newline required, max 64 KiB per line)
  and exit. One foreground request and one streaming child per view.
* terminal: only manifest.json. programs.start specifies argv for a new terminal split.
  Exit the TUI normally. Disabling removes the launcher and leaves a running PTY alone.

Fixed exec returns {status,output} with a 12 second timeout. Web plugins can also declare
`"permissions":{"exec":{"git":"/usr/bin/git"},"workspaces":true}`. Use
`await tako.exec("git",["status","--short"])` for separate stdout, stderr and exitCode.
Up to four requests can run at once. Dynamic requests allow 120 seconds and 128 KiB
of encoded arguments. Each output stream is limited to 8 MiB. Permission to pass
arbitrary arguments grants full access to the executable, including its subprocesses.
Only use trusted plugins and repositories. Workspace access adds tako.workspaces()
and tako.switchWorkspace(id). Git Review also uses tako.openDirectory(path).
Stop targets the direct child,
not arbitrary descendants. Use cooperative programs. Native and web instances are recreated
when their owning pane changes directory, is hidden, is reloaded or changes placement.
SwiftUI owns placement, no arbitrary Swift source or binary extensions are loaded.
