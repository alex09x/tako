# Configuration

Tako reads one text file, `~/.config/tako/config`. Most of what is in it can also be
changed in **Settings** (<kbd>Cmd</kbd> + <kbd>,</kbd>) or with `takoctl config`; all
three write the same lines. A setting that is not in the file has its default.

`~/.config/tako-core/config`, the older location, is read first when it exists. Setting
the environment variable `TAKO_CONFIG_PATH` makes Tako read that file alone.

Tako reads the file at launch and on **Reload Configuration**
(<kbd>Cmd</kbd> + <kbd>Shift</kbd> + <kbd>,</kbd>, or `takoctl config reload`). Settings
about windows apply to windows opened after the reload.

## Syntax

```ini
# -*- mode: ini; -*-
# vim: set filetype=ini :

# A comment takes a whole line.
font-size = 14
title = "  spaces kept  "
keybind = cmd+t=new_tab
```

- Each line is `key = value`. Spaces around the key and the value are dropped.
- Only the first `=` separates them, so a value may contain more.
- One pair of matching quotes around a value, `"…"` or `'…'`, is removed. Use quotes to
  keep spaces at the ends.
- A `#` starts a comment only at the beginning of a line. After a value it belongs to the
  value: `font-size = 14 # big` is not a number.
- There are no sections, no nesting and no line continuation.
- When a key appears twice, the last line wins. The [repeatable keys](#repeatable-keys)
  add up instead.
- `key =` with nothing after it is the same as leaving the key out.
- Names and values are case-sensitive unless a table below says otherwise.

The format is close to INI, so an editor's INI mode highlights it. The two comment lines
at the top of the example tell Emacs and Vim to use it.

## Mistakes

Tako starts even if lines in the file are wrong. It skips them, uses the defaults for
those settings, and shows what it skipped with line numbers:

```
line 3: expected `key = value`, found `font-size 14`
line 7: unknown configuration key: font-sise
line 9: copy-on-select: expected true, clipboard or false, found `yes`
```

`takoctl config reload` prints the same list.

## From the command line

```sh
takoctl config list                    # every setting with its value or default
takoctl config list --filter sidebar   # only names containing "sidebar"
takoctl config get font-size theme
takoctl config set font-size=14 copy-on-select=clipboard
takoctl config add keybind=cmd+j=jump_to_prompt:next
takoctl config unset font-size
takoctl config path
```

Lines starting with `#` in the output are settings the file does not set. Their default
follows, or what Tako does when there is no single default value.

## Kinds of value

| Kind | Written as |
| --- | --- |
| true or false | exactly `true` or `false` |
| color | `#f4581c`, `f4581c` or `244,88,28` |
| duration | `500ms`, `10s`, `2m`, `1h`, combined as `1m30s`; a bare number is seconds |
| list | words with commas between them |

## Repeatable keys

`keybind`, `trigger`, `palette`, `font-feature`, `custom-shader` and
`snapshot-redact-pattern` may appear on several lines. Each line adds one more.

## Theme and colors

A theme sets many of these at once. A line in the config wins over the theme.

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `theme` | a theme's name, or `light:NAME,dark:NAME` to follow macOS | `TakoCore` | The terminal's theme. `takoctl theme list` prints the names. |
| `app-appearance` | `system`, `light`, `dark` | `system` | Colors of the sidebar, menus and settings, separate from the terminal theme. |
| `background` | color | `#14100e` | Terminal background. |
| `foreground` | color | `#ede6df` | Terminal text. |
| `cursor-color` | color | `#f4581c` | Cursor. |
| `selection-background` | color | `#352b23` | Background of selected text. |
| `selection-foreground` | color | each cell keeps its color | Color of selected text. |
| `selection-invert-fg-bg` | true or false | `false` | Swap text and background colors in a selection instead of using the two colors above. |
| `palette` | `INDEX=COLOR`, index 0 to 255 | the theme's | One palette color, for example `palette = 1=#d54e53`. Repeatable. |
| `bold-is-bright` | true or false | `false` | Draw bold text in the first eight colors with their bright versions. |
| `background-opacity` | 0 to 1 | `1` | Below 1 the window is translucent. |
| `background-blur` | whole number, 0 or more | `0` | Blur behind a translucent window. `background-blur-radius` is another name for it. |
| `window-colorspace` | `srgb`, `display-p3` | `srgb` | Color space the colors are read in. |

## Font

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `font-family` | a font family | the theme's | `takoctl theme fonts` lists the monospaced ones. |
| `font-family-bold`, `font-family-italic`, `font-family-bold-italic` | a font family | `font-family` | Families for styled text. |
| `font-size` | points, may be fractional | `13` | Settings and `takoctl` accept 6 to 72. |
| `font-weight` | 100 to 900 | `400` | Weight of regular text. |
| `font-weight-bold` | 100 to 900 | `700` | Weight of bold text. |
| `font-weight-italic` | 100 to 900 | `400` | Weight of italic text. |
| `font-weight-bold-italic` | 100 to 900 | `700` | Weight of bold italic text. |
| `font-style`, `font-style-bold`, `font-style-italic`, `font-style-bold-italic` | a face name such as `Medium`, `default`, or `false` | `default` | Pick a face by name. `false` draws that style with the regular face. |
| `font-synthetic-style` | `true`, `false`, or a list of `bold`, `italic`, `bold-italic`, each also as `no-…` | `true` | Which styles Tako may imitate when the family lacks them. |
| `font-feature` | OpenType features: `ss01`, `-calt`, `cv01=2` | the font's own | A list, or one per line. Repeatable. |
| `adjust-cell-width`, `adjust-cell-height`, `adjust-font-baseline`, `adjust-underline-position`, `adjust-underline-thickness` | whole points (`2`, `-1`) or a percentage (`10%`) | no change | Adjust what is measured from the font. |
| `cell-width`, `cell-height` | points above 0 | measured from the font | Fixed cell size. `cell_width` and `cell_height` are other names for them. |
| `grapheme-width-method` | `unicode`, `legacy` | `unicode` | How many columns an emoji sequence or another cluster takes. |

## Cursor

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `cursor-style` | `block`, `bar`, `underline`, `block_hollow` (drawn as `block`) | `block` | Shape, until a program chooses its own. |
| `cursor-style-blink` | true or false | `true` | Blinking. |
| `cursor-opacity` | 0 to 1 | `1` | Transparency of the cursor. |
| `cursor-thickness` | points above 0 | set by Tako | Thickness of the bar and the underline. |
| `cursor-click-to-move` | true or false | `true` | A click in the command line moves the cursor there. |

## Padding and shaders

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `window-padding-x` | points, or `LEFT,RIGHT` | `0` | Space at the sides of the text. |
| `window-padding-y` | points, or `TOP,BOTTOM` | `0` | Space above and below the text. |
| `window-padding-balance` | true or false | `false` | Spread leftover space evenly instead of leaving it right and below. |
| `window-padding-color` | `background`, `extend`, `extend-always` | `background` | Fill that space with the background or with the nearest cell's color. |
| `custom-shader` | path to a shader file | none | Applied in file order. A relative path starts at the config's folder. Repeatable. |
| `custom-shader-animation` | `true`, `false`, `always` | `true` | Animate shaders in the focused terminal, never, or in every terminal. |

## Windows and tabs

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `initial-window` | true or false | `true` | Open a window at launch. |
| `quit-after-last-window-closed` | true or false | `false` | Quit when the last window closes. Otherwise Tako stays in the Dock, and a click there opens a window. |
| `maximize` | true or false | `false` | Open new windows maximized. |
| `window-width`, `window-height` | columns and rows | chosen by Tako | Size of a new window. Both are needed; the smallest is 10 by 4. |
| `window-position-x`, `window-position-y` | whole numbers | chosen by macOS | Where a new window opens. Both are needed. |
| `window-step-resize` | true or false | `false` | Resize in steps of a whole cell. |
| `window-decoration` | `auto`, `client`, `server`, `none` | `auto` | `none` hides the title bar and borders. The other three are the same on a Mac. |
| `window-new-tab-position` | `current`, `end` | `current` | A new tab goes after the current one or at the end. |
| `window-inherit-working-directory` | true or false | `true` | New windows, tabs and splits start in the focused terminal's directory. |
| `window-inherit-font-size` | true or false | `true` | They also take its zoomed font size. |
| `window-save-state` | `always`, `never`, `default`, in any case | `always` | Restore windows after a relaunch. `default` follows the macOS setting. |
| `window-save-content` | true or false | `true` | Restore the screen and scrollback too. `false` removes what was saved. |
| `window-save-content-limit` | megabytes | `64` | How much all saved tabs may take together. |
| `title` | text | set by the program | A fixed window title. |
| `window-title-font-family` | a font family | the system font | Font of the window title. |
| `tab-style` | `pill`, `classic` | `pill` | Look of the tabs. |
| `progress-style` | `all`, `none`, or a list of `dock`, `tab`, `window` | `all` | Where a command's progress shows. |
| `workspace-sync-window-frame` | true or false | `false` | A workspace switch keeps the window's place and size. `workspace-inherit-window-frame` is another name for it. |
| `macos-titlebar-style` | `tabs`, `transparent`, `native`, `hidden` | `tabs` | Title bar style; `tabs` puts the tabs in it. |
| `macos-titlebar-proxy-icon` | `visible`, `hidden` | `visible` | The folder icon in the title bar. |
| `macos-window-buttons` | `visible`, `hidden` | `visible` | The close, minimize and zoom buttons. |
| `macos-window-shadow` | true or false | `true` | The window's shadow. |
| `macos-hidden` | `never`, `always` | `never` | `always` hides Tako from the Dock and the app switcher. |
| `macos-icon` | `official`, `custom-style`, `custom` | `official` | `custom-style` draws the mark with the three settings below. There is no setting for an icon file yet, so `custom` shows the official icon. |
| `macos-icon-frame` | `aluminum`, `beige`, `plastic`, `chrome` | `aluminum` | Frame of the `custom-style` icon. |
| `macos-icon-ghost-color` | color | set by Tako | Color of the mark in the `custom-style` icon. |
| `macos-icon-screen-color` | list of colors | set by Tako | Background gradient of the `custom-style` icon, top to bottom. |

## Quick terminal

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `quick-terminal-position` | `top`, `bottom`, `left`, `right`, `center` | `top` | Edge it slides from. |
| `quick-terminal-screen` | `main`, `mouse`, `macos-menu-bar` | `main` | Display it opens on. |
| `quick-terminal-animation-duration` | seconds | `0.2` | How long it slides. |
| `quick-terminal-autohide` | true or false | `true` | Hide it when another window gets the focus. |
| `quick-terminal-space-behavior` | `move`, `remain` | `move` | On a Space change, move with you or stay. |

## Mouse, clipboard and links

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `copy-on-select` | `true`, `clipboard`, `false` | `true` | `true` copies a selection for **Paste from Selection**, `clipboard` also to the clipboard. |
| `safe-paste` | true or false | `true` | Ask before pasting several lines at a prompt. |
| `clipboard-read` | true or false | `false` | Let programs read the clipboard through OSC 52. |
| `link-url` | true or false | `true` | Find URLs in the output and make them clickable. |
| `editor` | a command | `$EDITOR`, `$VISUAL`, then `code` | Opens a file path you <kbd>Cmd</kbd>-click. |
| `mouse-hide-while-typing` | true or false | `false` | Hide the pointer while you type. |
| `mouse-shift-capture` | `false`, `true`, `always`, `never` | `false` | Who gets <kbd>Shift</kbd> in a program that uses the mouse. `false` and `true` let the program change it; `never` always selects, `always` always goes to the program. |
| `focus-follows-mouse` | true or false | `false` | Focus the split under the pointer. |

## Shell and sessions

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `working-directory` | `home`, `inherit`, or a path | `home`; `inherit` when started from a shell | Where the first terminal starts. |
| `shell-integration` | `detect`, `none`, `bash`, `elvish`, `fish`, `zsh` | `detect` | Which integration script a new shell gets. |
| `shell-integration-features` | a list of `cursor`, `sudo`, `title`, `ssh-env`, `ssh-terminfo`, `prompt`, `highlight`, `path`, each also as `no-…` | `sudo,prompt,highlight,path` | Turn parts of the integration on or off. |
| `scrollback-limit` | bytes | `10000000` | History per terminal, 1,000 bytes to a line. |
| `session-persistence` | true or false | `false` | Experimental: shells keep running after Tako quits and are attached again. |
| `confirm-close-surface` | `true`, `always`, `false` | `true` | Ask before closing a terminal: while a program runs, always, or never. |
| `remote-control` | `local`, `on`, `off`, in any case | `local` | Who may use `takoctl`: programs in Tako's own panes, every program you run, or nobody. |
| `snapshot-redact-pattern` | a regular expression | none | Text to hide in saved screens, where stars take its place. A pattern sees one line at a time, with all the rows that it is wrapped over. When the patterns change, the screens that are saved already are searched again. Repeatable. `snapshot-redaction-pattern` is another name for it. |

## Commands and notifications

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `command-marks` | true or false | `true` | Marks beside prompts and on the scrollbar. |
| `command-durations` | true or false | `false` | How long a command took, beside its mark. |
| `command-timestamps` | true or false | `false` | When it started, beside its mark. |
| `sticky-command-header` | true or false | `true` | Keep the command at the top while you scroll through its output. |
| `notify-on-command-finish` | `never`, `unfocused`, `always`, in any case | `never` | Signal when a command ends: only in a terminal you are not looking at, or in any. |
| `notify-on-command-finish-after` | duration | `5s` | Shorter commands never signal. |
| `notify-on-command-finish-action` | a list of `bell`, `notify`, each also as `no-…` | `bell` | Ring the bell, send a notification, or both. |
| `quiet-commands` | program names, commas or spaces between | the built-in list | Programs that never show as working. |
| `busy-commands` | program names, commas or spaces between | the built-in list | Programs that always do. |
| `trigger` | see [Triggers](#triggers) | none | Highlight output or notify when it matches. Repeatable. |
| `passive-regex-triggers` | true or false | `true` | Turn all triggers on or off. |

## Status and sidebar

The values in this table are read in any case.

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `status-show` | true or false | `true` | `false` removes status rings, borders and icons from tabs, the sidebar and panes. Tako still tracks the status, and notifications still come. |
| `status-animate` | true or false | `true` | `false` keeps the colors without motion. Reduce Motion in macOS does the same. |
| `tab-status-color-working` | color | `#f4581c` | A program or agent is working. |
| `tab-status-color-waiting` | color | `#ff7a3d` | It waits for you. |
| `tab-status-color-done` | color | `#7bd88f` | It finished, and you have not looked yet. |
| `tab-status-color-error` | color | `#d54e53` | It failed. |
| `tab-status-color-idle` | color | `#8a7f76` | Nothing is going on. |
| `activity-alert` | `unfocused`, `always`, `never` | `unfocused` | When a terminal that needs you, finishes or fails plays a sound. |
| `activity-sound-needs-you` | a macOS sound such as `Glass`, or `none` | `Glass` | Sound when it needs you. |
| `activity-sound-done` | the same | `Hero` | Sound when it finishes. |
| `activity-sound-failed` | the same | `Basso` | Sound when it fails. |
| `sidebar-style` | `classic`, `minimal`, `compact` | `classic` | Two lines per session, one roomy line, or one small line. |
| `sidebar-group` | `workspace`, `status` | `workspace` | Group sessions by workspace or by what they need. |
| `sidebar-text-size` | `small`, `default`, `large` | `default` | Size of the text. |
| `sidebar-secondary-text` | `soft`, `default`, `strong` | `default` | How strongly folders, branches and ports read. |
| `sidebar-server-icon` | `rack`, `terminal`, `cloud`, `globe`, `dot` | `rack` | Icon beside a remote server. |
| `sidebar-count-waiting`, `sidebar-count-error`, `sidebar-count-done` | true or false | `true` | Which counts the sidebar shows. |

## Keyboard

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `keybind` | see [Key bindings](#key-bindings) | Tako's own | One shortcut. Repeatable. |
| `macos-option-as-alt` | `false`, `true`, `left`, `right` | `false` | Which <kbd>Option</kbd> key sends Alt instead of typing special characters. |

## Updates

| Key | Values | Default | What it does |
| --- | --- | --- | --- |
| `auto-update` | `on`, `off`, in any case | `on` | Look for a new version at launch. `check` and `download` mean `on`. |

## Accepted without effect

Tako reads these so that a config shared with other tools loads without errors. They do
nothing in this version: `auto-update-channel`, `command`, `macos-auto-secure-input`,
`macos-secure-input-indication`, `resize-overlay`, `resize-overlay-position`, `scrollbar`,
`unfocused-split-fill`, `unfocused-split-opacity`.

## Key bindings

`keybind = TRIGGER=ACTION` binds a shortcut and takes it away from the action that had it.

```ini
# -*- mode: ini; -*-
# vim: set filetype=ini :

keybind = cmd+t=new_tab
keybind = cmd+shift+arrow_down=goto_split:down
keybind = cmd+d=unbind
keybind = double-shift=leader
```

- The modifiers are `cmd` (also `super`, `command`), `shift`, `ctrl` (`control`) and `opt`
  (`alt`, `option`).
- A key is one character, `f1` to `f35`, or a name: `enter`, `tab`, `space`, `escape`,
  `backspace`, `delete`, `arrow_up`, `arrow_down`, `arrow_left`, `arrow_right`, `home`,
  `end`, `page_up`, `page_down`, `plus`, `minus`, `equal`, `comma`, `period`, `slash`,
  `backslash`, `semicolon`, `quote`, `backquote`, `bracket_left`, `bracket_right`.
- `unbind` as the action only frees the shortcut. `keybind = clear` drops every binding
  above it, Tako's own included.
- `leader` also takes `double-command`, `double-shift`, `double-shift-space` and `off` as
  its trigger.
- Sequences such as `ctrl+a>n` are not supported.

`takoctl config shortcut list` prints every action with its current shortcut:

| Group | Actions |
| --- | --- |
| Tabs and windows | `new_tab`, `close_surface`, `close_tab`, `goto_tab:1` to `goto_tab:9`, `goto_tab:next`, `goto_tab:previous`, `move_tab:1`, `move_tab:-1`, `new_window`, `close_window`, `close_all_windows` |
| Splits | `new_split:right`, `new_split:down`, `goto_split:next`, `goto_split:previous`, `goto_split:left`, `goto_split:right`, `goto_split:up`, `goto_split:down`, `toggle_split_zoom`, `equalize_splits`, `resize_split:left,10`, `resize_split:right,10`, `resize_split:up,10`, `resize_split:down,10` |
| Workspaces | `next_workspace`, `previous_workspace`, `new_workspace` |
| Terminal | `quit`, `increase_font_size:1`, `decrease_font_size:1`, `reset_font_size`, `jump_to_prompt:previous`, `jump_to_prompt:next`, `toggle_quick_terminal`, `reload_config`, `open_config`, `toggle_command_palette`, `leader` |
| Edit and search | `copy_to_clipboard`, `paste_from_clipboard`, `paste_from_selection`, `undo`, `redo`, `select_all`, `select_command_output`, `start_search`, `find_all`, `navigate_search:next`, `navigate_search:previous` |

## Triggers

`trigger = REGEX = ACTION:COLOR:STYLE:TITLE`. Everything after the expression is optional.
The first `=` ends the expression, so it cannot contain one.

```ini
# -*- mode: ini; -*-
# vim: set filetype=ini :

trigger = \bERROR\b = highlight:red:box
trigger = deploy finished = both:green:background:Deploy
trigger = TODO
```

- `ACTION` is `highlight` (the default), `notify` or `both`. Notifications come only from a
  terminal you are not looking at.
- `COLOR` is a color as above or one of `red`, `orange`, `yellow` (the default), `green`,
  `cyan`, `blue`, `purple`, `magenta`, `white`, `gray`.
- `STYLE` is `background` (the default), `underline`, `box` or `bold`.
- `TITLE` is the notification's title.
