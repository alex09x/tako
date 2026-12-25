# Tako Remote — macOS and Linux

## Goal

Run a shell or coding agent on a remote Mac or Linux host, disconnect, and
return to its live PTY and screen. Clients use the same command name on both
platforms. Supported hosts are macOS arm64, Linux x86_64 and Linux arm64. SSH login,
a supported runtime and a host that stays awake are prerequisites. Rebooting
the host ends its processes. On systems that reap user processes on logout,
configure an appropriate user service before relying on unattended work.

## Local server

Installed copies register Tako Server as a macOS login item. The crab in
the menu bar opens the server status and session list. Closing the terminal
leaves the server running. A new local shell starts the broker on demand if
it has stopped. macOS controls whether a login item may launch.

Windows, tabs, splits, Quick Terminal and explicit commands use the bundled
TRP client over a private Unix socket. An older persistent pane can reattach
to its existing runtime. A standalone pane without a persistent session
opens a new server shell in the saved directory. Existing TRP clients
attach directly. A pane that you close leaves its session running. Choose
**+ → Resume Local Session…** to get it back. Use `exit` in the shell to end
it. The program in a pane gets every key, Ctrl+backslash included.

Brokers advertising `layout.v1` persist their layout in ~/.tako-layout/layout.json,
or in the directory that `TAKO_SERVER_DIR` names.
Use `tako --json server layout get` locally or `tako --json remote layout HOST get`
over SSH. Each broker gets its own part of the tree, including window frames,
tab order, split ratios, pane rectangles, stacking, focus and minimize shelf.
The Mac retains a local recovery journal for relaunch and offline use. After a
reboot a missing generated local session starts a fresh shell in its directory.

Adding or connecting to a server restores its saved layout automatically when
this Mac has no panes open for that host. Starting with Tako 0.3.0, the saved
tabs join the window where you connected. Your existing tabs stay in place.
Windows you opened separately still reopen separately when you relaunch Tako.
**Restore Server Layout** in the
server menu retries the import. If another client has a session of the
layout, its pane says so, and Return offers to watch it or to take it over.
The server checks revisions on writes. A client with an older copy keeps
its local changes separate until the newer layout is restored.

The layout includes the theme, the colors and the font that you have chosen
for a workspace, a tab or a pane. A theme is a file on one Mac, so its colors
and its font go along with its name. A Mac without the theme shows the same
colors. Anything else that another client has written into the layout stays
there when Tako saves its own changes.

## One writer, many viewers

One client at a time types into a session. When you open a session that
another client has, Tako asks what to do. **Watch** shows the session in the
pane, with its colors and scrollback, and nothing you type there reaches it.
**Take Over** disconnects the other client and gives you the keyboard. The
other pane keeps its last picture, and Return there offers the same choice.

A pane that watches says **Watching** above the terminal, with a **Take Over**
button beside it. It keeps the grid of the session, which is the size that the
writing client has. In a smaller pane the text gets smaller, and in a larger
one it has a margin. A program that you only watch can neither read nor change
your clipboard.

From the command line use `tako session view NAME` to watch and
`tako session attach NAME --takeover` to take a session over. A terminal other
than Tako is asked to take the size of the session. If it does not, the command
says which size it needs. In Tako, `takoctl pane takeover` takes the session
over for a pane that watches it or has lost it to another client.

Sessions that were started by Tako 0.3 or older cannot be watched or taken
over. Detach them in the other client first. After an update of Tako this
applies to the sessions from before the update, until you start them anew.

## Updates

An update of Tako replaces the server on this Mac at its next launch if no
client has any of its sessions. Otherwise that happens at a later launch. The
sessions keep running either way.

A host keeps the tools that Tako has installed there until you update them. If
they are older than the ones this Tako brings, Tako offers the update when you
connect, and the menu of the server has **Update Tako Server…**. From the
command line, `tako server probe HOST` says what is there and
`tako server update HOST` replaces it:

- The new files are uploaded, checked and tried before anything changes. If a
  step fails, the old ones stay.
- The server there is restarted. Sessions keep running, and the panes of Tako
  reconnect by themselves. On the command line `tako remote view` does the same,
  `tako remote attach` only with `--reconnect`, and `tako remote run` never. A
  server that runs as a [login service](#optional-login-services) stays one. If
  your connection breaks before that, update once more.
- Tools that are newer than the ones this Tako brings are left alone, and so is
  a link in `~/.local/bin`.

On a Mac with Tako.app the server belongs to the app. Update the app there to
get a newer one.

## Remote panes on relaunch

The desktop journal keeps the host, port, session name, PID and creation time
alongside each remote pane's UUID. The workspace, split tree, canvas geometry,
focus and minimize shelf use the same records as local panes. Only a saved host
can reconnect automatically. While the server does not answer, Tako keeps
trying. Return in the pane tries at once. A session that another client has,
or that is no longer there, waits for Return too. A clean shell exit closes
its client.

When a connection breaks, the client comes back by itself and shows the output
it has missed, or draws the whole screen again. It gives up after five tries,
which take half a minute or longer, and Return reconnects. A pane that was
watching comes back watching. A connection that only goes silent is noticed
after about 15 seconds. What you type until then may or may not reach the
program, so look at the screen before you type it again. A host with an older
Tako Server can take your own lost connection for another client until it
notices the break. After an update of its tools the session is free again.

In Settings → Interface → Sidebar, choose a remote server icon. The config key
is `sidebar-server-icon`. Choices are `rack` (default), `terminal`, `cloud`,
`globe` and `dot`.

## Architecture and trust

- OpenSSH authenticates both ends and encrypts the connection. Use the user's
  existing SSH config, keys, jump hosts and known hosts. No agent forwarding,
  remote TCP listener or password database. Use a fixed remote command with
  no PTY. User input and program arguments travel as data.
- A per-user Rust broker serves a private Unix socket. The SSH process connects
  to it and relays frames over stdin and stdout. A client connection can carry
  many independently numbered streams. The broker must never share its directory
  with the older persistent panes of the app or with a different machine.
- One existing tako-session daemon per shell owns the PTY and terminal state.
  The broker discovers live sockets. It speaks protocol 4 with them, and
  protocol 3 with the runtimes of older versions, which stays frozen. The
  broker can restart independently of the terminals. The adapter, broker,
  wire specification and both SDKs live in tako-core. The app consumes the
  Rust client and Swift package.
- The SSH account is the trust boundary. Someone who can launch an arbitrary
  process here already has shell access. Never expose the broker to untrusted
  web plugins. Validate session names, command arrays and frame lengths. Keep
  file, clipboard, workspace and approval capabilities separate. Avoid logging
  command bodies and screen contents.

## Delivery and acceptance

1. Preserve the macOS launcher, legacy +actions, takoctl and its exit codes.
   Add unified server, local session and remote operations to the Rust CLI.
2. Run a broker and SSH bridge on both targets. Verify commands, independent
   session names, attach-only behavior, guarded closure, full-screen restore,
   input, resize, disconnect and reconnect. Test transport loss during writes.
   Never retry a mutation automatically.
3. Integrate host selection into SSH Manager and the session sidebar. Surface
   offline state, remote progress, agent status and notifications. Handle
   ownership transfer explicitly. A viewer may not resize or type. Recover
   streams by identity and re-snapshot on reconnect.
4. Add a verified host installer, service lifecycle for launchd and systemd,
   optional persistent connections, host-scoped plugin permissions and a
   remote SDK for files, Git, container management and metrics. Add explicit
   approval before clipboard, prompt and overlay forwarding.
5. Profile each platform separately. Record environment, sample count, payload
   and p50/p95/p99. Separate SSH setup from warm requests. Measure keystroke
   RTT, resize, reconnect, empty and 10k-line snapshots, output throughput,
   memory and idle CPU. Exercise 1/10/50/100/500 sessions and a slow observer.
   Compare SSH and SSH plus tmux at loopback, 2/30/100/200 ms RTT and 0/0.5/2%
   loss in isolated networks. Performance results are reports, not timing
   assertions in functional tests. Initial goals to validate: idle broker under
   20 MiB and 0.1% of one core, local added p95 under 1 ms, warm LAN empty
   attach under 50 ms and history restore under 500 ms.

These milestones describe the plan. The command reference below tracks the
implemented subset.

## Getting started

Use Tako 0.4.0 or later for this walkthrough. Watching also needs updated tools
on the host and a session that was started with them. Replace `build-mac` with a
working SSH host alias.
The macOS launcher forwards commands to its sibling takoctl. With no arguments
it still opens the app. Existing takoctl scripts and +actions continue to work.

```sh
tako server install build-mac
tako remote status build-mac
tako remote create build-mac compile --cwd /Users/me/project -- /bin/sh
tako remote list build-mac
tako remote attach build-mac compile --reconnect
tako remote view build-mac compile
tako remote snapshot build-mac compile
tako remote close build-mac compile
tako remote run build-mac review --cwd /Users/me/project -- codex
```

`attach` and `view` hold the terminal until you leave with Ctrl+backslash. A
session made with `run` ends with its program, so there is nothing to close.

The app builds against the published Rust and Swift clients from TakoCore 0.4.0.
The builder verifies its three host archives against `packaging/remote-tools.json`
and includes a local server helper. No sibling checkout is required.
For a short command use `remote run` or its
local equivalent `tako session run NAME -- PROGRAM ARG...`. A private start
gate waits for the broker to attach before starting the program. The original
client gets its exit code while connected. Detach returns immediately.
An interrupted connection does not retry the command or retain an exit
receipt. A PTY has terminal line discipline and combines stdout and stderr.
Use `create` for detached, long-lived processes only.

Type Ctrl+backslash by itself to detach from a session that you have attached
to in a shell. With `--no-detach-key` the program gets that key, too.
The command runs as the remote SSH
account, with its own tools and sign-in state. Install checks the target OS
and architecture, verifies the pinned runtime and upload digests and refuses
existing files in ~/.local/bin. A manual install or update accepts two
additional paths to the matching unmodified server and session binaries from
the release.

On either host use `tako session create NAME`, `tako session list`,
`tako session attach NAME`, `tako session view NAME`,
`tako session snapshot NAME` and `tako session close NAME`. On a host with a
separate Tako.app launcher, `~/.local/bin/tako` selects the installed
standalone CLI explicitly.
Use `tako server start|status|stop` for the local broker. Every other request
starts the broker if it is down. Stopping it disconnects clients but leaves shells
alive. A snapshot is plain text, limited to 174762 UTF-8 bytes.

Open the **+** menu at the top of the session sidebar.
Choose **Add Remote Server** and enter an SSH alias, `user@host:2222` or `user@[::1]:2222`.
To start a shell, hover over the connected server and click **+** on its row.
**New Session** and ⌘T create local terminals with the selected backend. Local rows keep their
existing layout. Each server appears below the workspaces in the same list.
Use the server menu to move it up or down. Search matches host names,
session names and directories. A tab opened here stays under its server
even when disconnected. Mixed splits remain visible in the workspace.

Tako checks the host with `tako server probe HOST`. When both host tools
are absent, the dialog offers the matching package. Cancel leaves the host
unchanged. A partial installation or an SSH failure does not trigger an install.
The remote session list appears only after the server answers a TRP handshake
and reports an available runtime. Use **Manage Servers** to disconnect or
forget an address. Disconnect detaches every pane of this app for that host,
minimized ones included. Other clients stay. The panes stay in their original
layout with input disabled.
The remote shells keep running. The disconnected state survives relaunch.
Choose **Connect** to resume the same sessions after an identity check.

**Forget Server…** offers two paths. **Forget Only** removes the address
and its panes from this Mac. The server keeps the sessions and layout.
**End Sessions…** lists the current account's Tako sessions and asks for
confirmation with the host and count. This includes sessions open on
other devices. Unsaved work can be lost. The broker must support TRP
`session.closeAll`. If the operation fails, the address stays saved.
Refresh the list before retrying because some sessions may have ended.

The SSH Manager plugin still offers an ordinary SSH terminal through
**Connect**. Its **Sessions** action uses the same server checks as the
native menu. After each refresh the sidebar waits three
seconds before querying again, or fifteen seconds after a failure. Use the
server menu to refresh immediately. Plus starts the account's default shell.
Click a row to attach or return to the open tab. If another client has the
session, Tako asks whether to watch it or to take it over. The pencil changes
the label on this Mac only.
Connected rows show the local opening time. Other rows show creation time.
The sidebar uses
non-interactive SSH and requires an already trusted host and working keys.
Disconnect also stops list refreshes. Saved addresses persist without credentials.
The sidebar and tabs opened from it ask OpenSSH to
reuse a connection to the same destination. Each channel owns its own TRP
stream namespace. Use `tako --share-ssh remote list HOST` to opt in from
the command line. The SSH master stays available for 30 seconds after the
last channel closes. The SSH server can limit simultaneous channels.
The command `tako connect HOST` lists sessions and adding NAME attaches.

## The protocol

Tako speaks the Terminal Remote Protocol, TRP 1 for short. Read the
[specification](https://datatracker.ietf.org/doc/draft-alex09x-terminal-remote-protocol/)
and the [SDK guide](https://github.com/alex09x/tako-core/tree/v0.4.0/remote).

SSH runs a fixed command, `exec "$HOME/.local/bin/tako" server connect`.
Every frame begins with ASCII TR1, one byte of kind, a big-endian u32 stream
ID and a big-endian u32 payload size. The maximum payload is 1 MiB.
Kinds are JSON-RPC (0), input (1), output (2), resize (3), end (4).
Resize uses the runtime's eight-byte little-endian row, column and pixel
dimensions. Start with hello and params.version 1. Use numeric request IDs,
stream zero for control and unique nonzero IDs for up to 32 concurrent
attachments. Methods include session.list, session.create, session.info,
session.attach, session.run, session.signal, session.snapshot, session.close
and server.stop. A run uses the attach stream with argv, cwd and size. When the
program ends, the final END frame brings one exit-status byte to the original
client. After a detach or a takeover it can be empty.
The CLI opens one TRP connection per invocation, and a new one for each try to
reconnect. A single connection supports multiple streams. Detach by ending a
stream. A client that reconnects names the session by its ID, and the server
checks that before it opens the new stream. For a session that has no ID the
client sends the process ID and the creation time, which a server that lists
`attach.identity` checks in the same way.

Client and server agree on extensions in hello. `attach.resume` is for returning
after a break, `session.view` adds viewers, and `attach.takeover` hands the
keyboard over. [Remote panes on relaunch](#remote-panes-on-relaunch) tells what a
break means for the screen. On the command line, keys that the session's terminal
has not taken are typed again only with `--reconnect --resend`, and only if no
other client had the keyboard in the meantime.

The per-session host process parses terminal output into a screen and
scrollback while detached. On attach it serializes its terminal state as VT
bytes for the local emulator. The stream then carries live PTY bytes. A new
detached session is initialized at 80×24 before the first user attaches.
The client reports the actual size on attach. This is screen reconstruction,
not a durable keystroke log, a video or a history of every agent action.

## Remote status

Inside a managed session use the absolute CLI path in the environment.
The broker stores status and progress in the runtime's labels and sends
live updates to the interactive client. The client targets its own local
pane only. The sidebar reads the latest labels on refresh.

```sh
"$TAKO_REMOTE_CLI" status set working --text "Checking sources"
"$TAKO_REMOTE_CLI" progress 60
"$TAKO_REMOTE_CLI" progress clear
"$TAKO_REMOTE_CLI" status set done
"$TAKO_REMOTE_CLI" notify "Build finished"
```

Generate a hook configuration fragment with `tako agent hooks codex` or
substitute `claude`, `gemini` or `antigravity`. Review and merge the fragment
on the host using the provider's normal configuration and trust flow.
The command prints JSON and leaves existing provider settings untouched.
The provider must inherit TAKO_REMOTE_SESSION and TAKO_REMOTE_CLI. An
external daemon without that context does not select a pane by guessing.

Use `"$TAKO_REMOTE_CLI" agent event EVENT` inside a session to test the flow.

| Event | Tab | Progress |
| --- | --- | --- |
| user_prompt_submit, pre_invocation, question_answered | working | indeterminate |
| permission_request | needs_approval | pause |
| question | waiting_for_input | pause |
| stop | done | clear |
| error | error | clear |
| interrupt, session_end | idle | clear |

The broker writes both labels together and forwards a combined event to
the attached clients, viewers included. The local client alone chooses the
destination pane.
The hook never grants permission or sends an answer. Notifications and
detail text are transient. Reconnecting recovers the last status and progress.
Interactive approval forwarding, remote plugin execution, automatic registration
of a login service on a host and adoption of existing app panes remain future work.

## Optional login services

The broker starts on demand. Use the templates in `tako-core/remote/services/`
only if you want it running at login. They assume the standalone CLI and
runtime live in `~/.local/bin`. Before switching, disconnect clients and
stop the on-demand broker. Running both instances will contend for one lock.
Neither service restores processes after a reboot.

On Linux place `tako-remote.service` in `~/.config/systemd/user/`. Run
`systemctl --user daemon-reload`, then
`systemctl --user enable --now tako-remote.service`. Remove the registration
with `systemctl --user disable --now tako-remote.service`. The user's login
manager determines whether processes can stay alive after logout.

On macOS copy `com.tako-core.remote.plist.in` to
`~/Library/LaunchAgents/com.tako-core.remote.plist`. Replace the first
ProgramArguments string with the absolute path of the installed CLI.
Run `launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.tako-core.remote.plist"`.
To unload, run `launchctl bootout "gui/$(id -u)/com.tako-core.remote"` and
remove the plist from LaunchAgents. Check either host with
`~/.local/bin/tako server status`.

## Validation

Run the focused Rust tests with `cargo test --manifest-path takoctl/Cargo.toml remote::`.
For the isolated PTY test set TAKO_TEST_SESSION to the absolute path of the
matching pinned binary and run
`cargo test --manifest-path ../tako-core/remote/Cargo.toml -p tako-server --test remote_sessions -- --ignored`.
`python3 scripts/linux-install-matrix.py TAKOCTL TOOLS` installs Tako Server in
the images of 24 Linux distributions (23 on arm64), types into a shell and updates
the server under it. It needs Docker and a debug build of takoctl on a Linux
machine, where `docker exec` takes the place of SSH. TOOLS is the directory
Contents/Resources/Remote of the app, or one like it.

Run `tako server bench 100` on a host and `tako remote bench HOST 100`
from the client. Each benchmark creates a temporary cat session, times a
single connection and attach, then reports distributions for requests,
snapshots and the round trip through the PTY. Results exclude GUI rendering.

### Preview 923 local capacity

The ignored `remote_scale` test uses a separate broker directory. Set
`TAKO_SCALE` to the maximum idle session count and `TAKO_TEST_SESSION`
to the runtime path. Run `cargo test --manifest-path ../tako-core/remote/Cargo.toml -p tako-server --test remote_scale -- --ignored --nocapture`.
It times ten list calls per level and twenty local PTY echoes in one extra
session. Each idle session runs cat. This measures neither network latency
nor hundreds of simultaneous model turns.

| Host | Idle PTYs | Median list (ms) | Extra PTY echo p95 (ms) |
| --- | ---: | ---: | ---: |
| macOS arm64 | 100 | 11.232 | 0.064 |
| Linux x86_64 | 100 | 4.358 | 0.045 |
| Linux x86_64 | 500 | 24.755 | 0.044 |

The Mac test stopped at 100 because the machine has a shared 511-PTY limit.

### Preview 919 measurements

One SSH connection per target on the test LAN, 100 warm samples per operation,
times in milliseconds. Connect is a single observation. These results include
the network path and do not isolate host performance.

| Target | Connect | PTY p50 | PTY p95 | PTY p99 | Empty snapshot p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| macOS arm64 | 179.1 | 3.794 | 6.199 | 8.290 | 5.651 |
| Linux x86_64 | 158.1 | 0.208 | 0.278 | 0.324 | 0.194 |

The packet-loss, sustained output and long-history tests in milestone 5 remain open.
