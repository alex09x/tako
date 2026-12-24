/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

pub const USAGE: &str = "\
usage: takoctl [--json] <command> [options]

commands:
  server --help           persistent local and remote sessions over SSH
  plugin list             list available panels in the target terminal
  plugin ACTION ID        enable, disable, open or toggle a panel
  theme [list|fonts|keys]  list themes, installed fonts, or supported appearance keys
  theme show NAME         print complete config (--json: response envelope)
  theme create NAME       global appearance, or --from PRESET | --file PATH | --stdin
  theme copy FROM TO      create TO from FROM
  theme set NAME K=V...    update appearance keys (or --file PATH | --stdin)
  theme unset NAME K...    remove settings
  theme rename OLD NEW    rename a user theme and its references
  theme delete NAME       delete an unreferenced user theme
  theme apply NAME        require --global | --workspace NAME_OR_UUID | --target PANE
  theme reset             same explicit scope; restore inherited appearance
  theme current           same scope; default: current pane; print effective config
                          --session ID and --pane ID alias --target ID
  version                 the running app and its protocol version
  tree                    windows, tabs and panes, with their directories
  send TEXT               type TEXT into the pane and press Enter (--no-enter: don't)
  type TEXT               type TEXT into the pane, no Enter
  key CHORD               press a key: enter, esc, up, f5, ctrl+c, alt+left, ...
  text                    print the pane's text (--lines N, --styled: preserve colors/attributes as ANSI SGR)
  screenshot [PATH]       capture pane as rendered PNG (--out PATH; default: stdout or file)
  tab-new                 a new tab in the pane's window (--cwd DIR, --no-select); prints its pane id
  split [DIRECTION]       split the pane: right, left, down or up (--cwd DIR, --child-of PANE,
                          --label NAME); defaults to right; prints the new pane id
                          tab-new, split, run and window new take --state STATE to open
                          the pane floating, maximized or minimized
  pane [state]            the pane's state: tiled, floating, maximized or minimized
  pane float|dock         float the pane over the grid, or put it back on the grid
  pane maximize|unmaximize  fill the tab with the pane, or put it back
  pane minimize|restore   put the pane on the shelf, or bring it back as it was
  pane set STATE          any of the four states in one step (--no-select: keep the
                          keyboard where it is)
  pane frame [X Y W H]    print or set the pane's frame in points from the tab's top
                          left; setting one floats the pane there, as dragging does
  pane move --window new  move the pane out of its tab into a new window
  pane move --into PANE   move the pane into PANE's tab beside it (--split right|left|
                          down|up, default right); a tab it leaves empty closes
  pane takeover           a pane that watches a session, or has lost it to another client,
                          types into it from now on; the other client is disconnected
  window [list]           every window: id, tabs, frame, minimized, fullscreen
  window new              a new window (--cwd DIR, --state STATE, --frame X,Y,W,H);
                          prints its pane id
  window state            the window of the pane (or --window ID)
  window minimize|restore minimize the window to the Dock, or bring it back
  window fullscreen [on|off|toggle]  enter or leave full screen
  window focus            bring the window forward
  window frame [X Y W H]  print or set its frame, in points from the bottom left
                          (--frame X,Y,W,H says the same)
  window close            close the window and its tabs, asking first as closing by
                          hand would; the last window needs --force where that quits
                          Tako (quit-after-last-window-closed = true)
  config [list]           every setting: set ones as KEY = VALUE, the rest commented
                          with their default (--filter TEXT)
  config get KEY...       a setting's value (every value of a repeatable one)
  config set KEY=VALUE... write settings to the config file and reload
  config add KEY=VALUE... add one more line of a repeatable setting (keybind, palette, ...)
  config unset KEY...     remove settings, back to their defaults
  config shortcut [list]  every action and its key chord (* = chosen by you)
  config shortcut set ACTION TRIGGER  bind a chord, e.g. new_tab cmd+t; one already in
                          use is refused unless --force
  config shortcut unset ACTION|reset  back to Tako's chord for one action, or for all
  config path|reload      the config file's path; reload it
  collapse [TARGET]       collapse a parent pane's subagents in tree and sidebar
  expand [TARGET]         expand a parent pane's subagents in tree and sidebar
  focus                   bring the pane forward and give it the keyboard
  title TEXT              the tab's title (empty restores the program's own)
  close                   close the pane, asking first when closing by hand would
  notify TEXT             a system notification about the pane (--title T); clicking it
                          brings the pane forward
  find TEXT               search every open tab, as Find in All Tabs does (--limit N);
                          each match with its pane and the command that printed it
  dialog                  the questions Tako has up (title, text, buttons); --press LABEL
                          presses a button (needs remote-control = on)
  ask MESSAGE             prompt user for a question, choice, confirmation or text
                          (--choice C, --choices C1,C2, --confirm, --timeout D,
                          --default V, --placeholder P, --title T)
  last                    the pane's last command: its line, directory, exit status, output
                          and ref (ID@EPOCH); in a pane run started, its program
  wait                    wait for the pane's running command (--command REF: that one;
                          --next: the next one) or run program to end; print it as last
                          (--timeout S: give up after S seconds). Not on its own pane's
                          running command, which is the wait itself.
  run -- PROGRAM ARGS...  run PROGRAM, as given -- no shell -- in a new tab (--split
                          right|down|left|up: a split; --cwd DIR); prints the pane id, or
                          with --wait its exit status and output (--timeout S)
  status [get]            print the pane's status (status, text, TTL, and tab indicator)
  status tab              print the target tab's visual status, dot color, and circle state
  status set STATUS       set the pane's explicit status (--text T, --ttl D)
  status clear            clear the pane's explicit status
  tab [status]            alias for status tab (inspect tab title, dot, and color)
  progress [STATE|0-100]  get or set progress: 0-100, indeterminate, error, pause, clear
  events                  stream terminal events as ndjson (--pane ID, --tab ID,
                          --workspace NAME, --type TYPES, --cursor N)
  history [QUERY]         search command history across sessions (--query Q, --limit N)
  triggers [list]         list active passive regex triggers
  triggers add PATTERN    register a passive trigger (--action highlight|notify|both,
                          --color C, --style background|underline|box|bold, --title T, --all-focus)
  triggers remove ID      remove a trigger by ID
  triggers clear          clear dynamically registered triggers
  workspace [list]        list all workspaces and tab counts
  workspace current       show the active workspace
  workspace history       show workspace transition history
  workspace switch NAME   switch to workspace NAME (^⌥] / ^⌥[)
  workspace create NAME   create a new workspace (--root DIR, --color C, --icon I)
  workspace delete NAME   delete workspace NAME (tabs move to Default)
  workspace assign [TAB]  assign a tab to a workspace (--workspace NAME)
  layout apply FILE       apply declarative layout from FILE (--approve: trust and run programs)
  layout save FILE        save current window's layout to FILE
  layout approve FILE     trust programs in layout FILE
  layout status FILE      show trust status of layout FILE (trusted, untrusted, changed)
  action [list] [PATH]    list project-local actions for current pane or directory
  action run ID           run project action ID (--approve: trust and run action)
  action approve [PATH]   trust project actions file
  action status [PATH]    show trust status of project actions file
  hooks list              list supported coding-agent hook adapters and their install status
  hooks status [AGENT]    show hook installation status for AGENT or all agents
  hooks install AGENT     install Tako lifecycle hooks into AGENT's configuration
                          (--yes: skip confirmation; --diff-only: only print diff; --config PATH)
  hooks uninstall AGENT   remove Tako lifecycle hooks from AGENT's configuration
                          (--yes: skip confirmation; --diff-only: only print diff; --config PATH)
  skills [list]           list supported coding agents and skill installation status
  skills status [AGENT]   show skill installation status for AGENT or all agents
  skills install AGENT    install Tako skill instructions into AGENT's directory; --all: every agent found here
                          (--yes: skip confirmation; --diff-only: only print diff; --skill-path PATH)
  skills uninstall AGENT  remove Tako skill instructions from AGENT's directory
                          (--yes: skip confirmation; --diff-only: only print diff; --skill-path PATH)
  mcp                     run stdio MCP server for agent integration (--capabilities SCOPES)
  resume set -- ARGS...   record how to resume what runs in a pane (--cwd DIR)
  resume show [TARGET]    show recorded resume session and auto-run approval status
  resume clear [TARGET]   clear recorded resume session
  resume run [TARGET]     manually execute recorded resume command
  resume approve [TARGET] approve command prefix for directory (--prefix P, --cwd DIR)
  input lock              lock the pane against accidental keyboard typing (--owner NAME)
  input unlock            unlock the pane for keyboard typing
  input takeover          take over keyboard input from an agent
  input handback          hand back input control to the agent (--owner NAME)
  input status            show input lock state, owner, and last activity attribution
  input log               show automated input activity log for the pane
  activity [TARGET]       show automated activity log for the pane (--export FILE, --clear)
  broadcast [start]       broadcast keyboard input across selected panes (--panes P1,P2... or all in tab)
  broadcast stop          stop broadcasting input
  broadcast status        show current broadcast status and participating panes
  session export FILE     export window or workspace session to FILE (--window ID)
  session import FILE     import session from FILE (untrusted: dropped escapes, no auto-run)
  session info FILE       inspect session FILE format version and summary
  overlay open FILE       open an artifact/document overlay in pane (--split right|down|left|up, --type html|markdown|image|pdf|diff);
                          --wait: until a <form action=\"tako-submit:\"> in it is submitted, then print
                          its fields as name=value lines (--timeout S); closing it first fails
  overlay close           close active overlay in target pane
  overlay status          show overlay state for target pane
  overlay reload          reload document in active overlay
  review open [PATH]      open diff review pane for worktree (--base BRANCH, --target-pane ID)
  review close            close active diff review pane
  review status           show review session status and pending comments count
  review files            list changed files in review session
  review diff [FILE]      show unified diff of all files or specific FILE
  review comment [ACTION] manage review comments (add, list, remove, clear; --file FILE, --line N)
  review send             send collected review comments as feedback to target pane
  diagnose [PATH]         export self-contained diagnostics bundle with secrets/paths redacted
                          (--out PATH, --stdout, --include-terminal, --benchmark)

options:
  --target ID|PREFIX|self|active   the pane (default: this pane, or the active one);
                          --pane ID says the same, except for events
  --window ID             window, session export: the window (ids from window list)
  --state STATE           tab-new, split, run, window new: tiled, floating, maximized, minimized
  --frame X,Y,W,H         window new, window frame, pane frame: the frame
  --force                 window close: close the last window even if that quits Tako;
                          config shortcut set: take a chord another action has
  --filter TEXT           config list: only settings whose name contains TEXT
  --panes P1,P2,...       broadcast: comma-separated list of target panes
  --client NAME           client name for identity and attribution (send, type, key; default: takoctl)
  --owner NAME            agent name for input lock / handback (default: agent)
  --child-of TARGET       split: child pane linked to parent (e.g. self or ID)
  --label NAME            split: label for child pane (e.g. subagent name)
  --approve               layout apply: trust layout file and allow running its programs
  --prefix PREFIX         resume approve: command prefix to approve for auto-run
  --choice CHOICE         ask: add a choice (can be repeated)
  --choices C1,C2,...     ask: comma-separated list of choices
  --confirm               ask: prompt for confirmation (Yes/No)
  --confirm-text TEXT     ask: custom confirmation button text
  --cancel-text TEXT      ask: custom cancel button text
  --placeholder TEXT      ask: placeholder text for text prompt
  --default VALUE         ask: default value on timeout
  --pane ID               events: filter by pane ID
  --tab ID                events: filter by tab ID
  --workspace NAME        events, workspace assign: filter or target workspace name
  --root DIR              workspace create: root directory for new tabs
  --color COLOR           workspace create: workspace color tag
  --icon ICON             workspace create: workspace icon name
  --type TYPES            events: filter by comma-separated event types
  --cursor N              events: resume streaming from cursor N
  --lines N               text, last, wait, run --wait: at most the last N lines of output
  --styled                text: include ANSI SGR color/styling escape codes
  --out PATH              screenshot: output PNG file path
  --export FILE           activity: export activity log to FILE
  --clear                 activity: clear activity log for target pane
  --file FILE             review: target file for diff or comment
  --line N                review: line number for inline comment
  --target-pane ID        review: destination pane for batched feedback
  --text TEXT             status text (truncated to 128 characters)
  --ttl DURATION          status time-to-live (e.g. 10m, 30s, 1h, 500ms)
  --timeout DURATION      ask, wait, run --wait: timeout (e.g. 30s, 1m, 10)
  --yes, -y               skip confirmation prompt for hooks install/uninstall
  --diff-only             print proposed diff without writing files
  --capabilities SCOPES   mcp: comma-separated capability scopes (read,layout,signal,input,overlay,config;
                          default: all but config; all: every scope)
  --skill-path PATH       skills install/uninstall: override target skill markdown path
  --config PATH           override agent configuration file path
  --json                  print the app's raw JSON answer
  --socket PATH           the control socket (default: $TAKO_SOCKET, or the app's)
  --bundle-id ID          find the socket of this build of Tako (default com.tako-core.terminal)
";
