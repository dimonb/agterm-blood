# agterm-blood

A clone of [agterm](https://github.com/umputun/agterm) written in Blood: a macOS terminal with a tree of
workspaces, sessions and companion sessions, which scripts and agents control over a unix socket.
The terminal itself is Blood's `bterm`; see `NOTICE.md`. Which version of agterm it follows, and how newer changes get
here: `UPSTREAM.md`.

## Requirements

Blood 0.0.27, the release that `package.blood` and `ctl/package.blood` name in `toolchain`; the libraries come from the
same release. A `blood` of another version switches to it by itself once it is installed (tried with 0.0.24):

    blood toolchain install 0.0.27

Without a `blood` yet, `tools/get-blood.sh DIR` downloads that release, checks it and unpacks it into `DIR`.

Blood has no backward compatibility before 1.0. To move to another release: change `toolchain` in both files, run
`blood pkg update` in both folders and `blood rewrite --to X.Y.Z --from 0.0.27`, read its notes and the release's
`UPGRADE.md` for what changes without an error, and put the checksums of the release into `tools/get-blood.sh`.

The released compiler for x86-64 Linux needs a CPU with AVX2, and so do the programs it builds unless `BLOOD_CPU=generic`
is set. For an older CPU the compiler itself has to be built from source that way.

CI (`.github/workflows/ci.yml`) runs `make check`, `make test`, `make linux` and what `make test-deep` consists of
(guard, more seeds, asan, ubsan) with it on Linux for every pull request, and tries the built app as a server: `python3 tools/try-serve.py build/agterm-blood`, which works on
macOS too. A job of its own runs `make test-pages`: the pages of reviews and files in a headless WebKit. The macOS parts, `native/*.m` and `make app`, are not built there.

`make app` also needs Xcode 26 for the icon.

## Run

    make run      # development build
    make app      # optimized build/AgtermBlood.app
    make test

The sessions of a running app live on in processes that run from the app's own files, also while the app itself restarts. macOS
looks at these files when a program in a session asks for the microphone, a protected folder and the like, and refuses while
they are missing or do not fit their signature. So `make app` builds and signs beside the old app and then renames file by file.
Do not delete and copy an app in `/Applications` by hand while it has sessions; after `make app` put the new one over it with

    make replace TO=/Applications/AgtermBlood.app

Nothing is removed there: when `codesign` names a file that only the old app had, remove that one.

State and the socket live in `~/Library/Application Support/agterm-blood`; settings in
`~/.config/agterm-blood/config.toml`, or `agterm-blood/config.toml` in `XDG_CONFIG_HOME` when that is set. `AGTERM_BLOOD_STATE_DIR` moves the state directory (keep it short:
socket paths stop at 104 bytes), and the settings with it, to `config/config.toml` inside; `--config <file>` names
another file. A second instance on the same directory refuses to start.

`keymap.conf`, `hooks.conf`, `ghostty.conf`, `remotes.conf`, `restore-denylist.conf` and `restore-envlist.conf` are read from
the directory of `config.toml` named above, whatever `--config` says. When `XDG_CONFIG_HOME` is set and its directory has none of them, but `~/.config/agterm-blood` has,
they are read there. Settings ▸ Key Mapping ▸ Config Directory, or `config_directory` in `config.toml`, names
another directory for them; `config.toml` itself stays. A directory chosen in Settings gets a copy of each of these files that
it does not have, and nothing in either place is replaced or removed. While the directory is not there, such as on a disk that
is not plugged in, or has neither `keymap.conf` nor `hooks.conf`, all files of the default one are used, and the
diagnostics say so. While the app runs it looks again at each reload of these files or of `config.toml`, and before it opens one to edit.

## Linux x86-64 (experimental)

With the pinned Blood compiler and matching standard library described above:

    blood pkg fetch
    make linux                  # use BLOOD=/path/to/blood if needed
    ./build/agterm-blood-linux-x86_64 --serve

`make linux` targets baseline x86-64 (`BLOOD_CPU=generic`, no AVX required).
`--serve` starts the control socket without opening a window. Set
`AGTERM_BLOOD_STATE_DIR` to use a separate state directory.

The windowed host needs development headers and libraries for Wayland, XCB
(with RandR), xkbcommon, wgpu-native, FreeType, HarfBuzz and Fontconfig, plus a
working Vulkan driver at runtime. The pinned Blood UI shader is rejected by
wgpu-native on the tested lavapipe setup. Windowed rendering was verified only
with a local Blood shader fix, which is not included here.

## Control

It speaks agterm's protocol. Its command line is `agbloodctl`, a Blood program of its own in `ctl/`, inside the app
beside the main binary. It takes the commands, options and exit codes of agterm's `agtermctl`, and without `--socket` it
finds this app by itself:

    agbloodctl tree

In the shells of this app `agtermctl` is a second name of the same program, and first on their PATH, before the one of an
installed agterm: the agent skill, the status hooks and your scripts call it so. The PATH is put in order after your
startup files have run, by the shell integration for zsh, bash, fish, elvish and nushell; with `shell_integration = false`, or in
another shell, your startup files have the last word. These shells get their own `AGTERM_*` variables, `AGTERM_STATE_DIR`
included, so the command never reaches a real agterm running beside this app. agterm itself is not needed.
`TERM_PROGRAM` is `agterm`, and `TERM_PROGRAM_VERSION` the version of this app that `tree` and `version` give.

The shell integration also marks the prompts and tells the app the directory. Elvish loads it only when asked to: put
`use ghostty-integration` in your `rc.elv`, the line that agterm takes too. It cannot mark where a prompt ends there. Nushell marks
its prompts and tells its directory by itself, unless its own `$env.config.shell_integration` turns that off.

The first launch offers the agent skill and the status hooks in a dialog, once, and not where an earlier run left its state, its
settings or its shells. **Later** leaves both for the Help menu.

The **Help** menu, and the command palette, install three things and say in a dialog what was done or what stood in the
way. The same from a shell:

    agbloodctl install cli      # a link in ~/.local/bin, or --dir DIR; an agtermctl there is not touched
    agbloodctl install skill    # the agterm skill for Claude Code and Codex
    agbloodctl install hooks    # agent status for Claude Code, Codex, Pi, OpenCode, Antigravity, Copilot and the shells
    agbloodctl install all

The skill is that of agterm at `65b07d6a` and tells agents what differs here. Reviews, the Files page, session panels, events of
pages, and calling actions, commands and methods of a page are in it. An installed one stays as it is until you install it again.

All can be repeated, and should be after the app has moved: the hooks remember where its command line is. Skill and hooks
take the place of the ones agterm installed. A configuration file they change is kept beside it as `.bak`, save the
shells' own, which get one marked block at the end; one they cannot parse, or that has other hooks in their place, is
left alone and named. From the menu the installs see the PATH and the variables of your login shell, `CODEX_HOME` and the
like. Tables and hooks that Codex or you added between the two marks in Codex's `config.toml` stay when the hooks are installed again;
agterm's own hooks there are written anew. When OpenCode does not tell its version, the dialog asks for it; in a shell that is `--opencode v1` or `v2`.

agterm commands with nothing behind them here are missing: `phone` `question` `server` `terminfo` `catalog` and its
internal `paste`, `zmx present`, `session overlay run-job`, `page-serve` and `page-attach`, and `sidebar panel attach`,
which hands a page of the sidebar to the iPhone app.

What has a name can be asked for by it:

    agbloodctl act toggle_split        # an action, as its key, its menu row or the palette does it
    agbloodctl call session.page --args '{"html":"/tmp/report.html","follow":true}'

`act --list` has every action name that `keymap.conf` takes, and those of the actions that only the palette has, such as
`closeSplit`. The answer says that the action is accepted, and it is done right after that, on what is selected then. So an action
that asks something holds nobody up. It is refused when the menu bar shows its row dimmed, when a dialog of the app or of macOS or a
context menu is open, and while an edge or a row of the sidebar is dragged. An open list of the app, such as the palette, dims most
rows too. Over nothing but such a list, the actions for the palettes and the lists of sessions and workspaces still put their own in
its place, or close it, as their keys do. While a menu of the menu bar is open the
app answers no command at all, and this one is done after it closes. On a host with `--serve` there is no `act`.

`call` sends the command as it is, prints the JSON answer, a refusal too, and exits 1 for that one; `call --list` has the names. It
refuses an argument that it does not know, a value of another type, and, for the twelve commands that close, delete, restart, reload,
paste or submit something, each argument that the command would pass over. Neither `act` nor its `action.run` can be asked for by a page.

`call PAGE_UUID:group.method` calls what an HTML file offers to scripts, see [Pages](#pages).

| Area | Commands |
|---|---|
| Read | `version`, with the `commit` of the build and what is `installed` by now; `tree`, see below; `window.list` `events.read` |
| Sessions | `session.new` `.duplicate` `.close` `.select` `.go` `.rename` `.move` `.flag` `.context` `.seen` `.collapse` `.expand` `.status` `.reveal` `.tint` `.info` `.progress` `.snooze` `.unsnooze` `.undo` `.restart` `.restore` `.terminate` `.close.checked` |
| Closed sessions | `recent.list` `.open` `.clear` |
| Companions | `session.companion.new` `.duplicate` `.move` `.promote` `.convert` |
| Text | `session.type` `.text` `.copy` `.paste` `.paste.text` `.selectall` `.search` |
| Panes | `session.split` `.split.close` `.split.close.pane` `.focus` `.resize` `.swap` `.scratch` `surface.cursor` `surface.zoom` |
| Overlays | `session.overlay.open` `.close` `.result` `.resize` `.hide` `.show` `.toggle` `.text` `.copy`, over the session or with `--pane` over one pane |
| Pages | `session.overlay.open` with `--html` `--url` `--markdown` `--text` `--image` `--pdf` `--folder`, then `.open.file` and `.diff` on a folder, `.page` `.reload` `.navigate` `.submit` `.call` `.result --page`; `.search` `.wrap` `.follow` `.files` `.changes` `.expand` on text and markdown pages; `session.page` `session.companion.page`; `sidebar.panel.open` `.close` `.reload` `.collapse` `.expand` `.height`; `insert` `insert.submit` `browser.links` `browser.clear` |
| Looks | `session.background` with an image, a text or a color; `dashboard` |
| Talking to the user | `notify` `session.hud.open` `.update` `.close` `pick.open` `.result` `.cancel` `ask.open` `.result` `.cancel` `.agent` `question.answer` `.presence` |
| [Reviews](#reviews) | `review.open` `.show` `.note` `.answer` `.submit` `.cancel` `.move` `.later` `.result` |
| Talking to other agents | `msg.send` `.read` `.ack` |
| Other Macs | `remote.list` `zmx.tree` `zmx.attach` `.attach.group` `session.remote.new` `session.reconnect` `session.lead` `window.remote.open` `.reconnect` `.dismiss` `session.detach` `.reattach` `workspace.detach` `.reattach` |
| Workspaces | `workspace.new` `.rename` `.select` `.go` `.move` `.delete` `.collapse` `.expand` `.focus` `.filter` `.flag` `.tint` |
| Window | `window.new` `.select` `.go` `.close` `.delete` `.rename` `.resize` `.move` `.zoom` `.fullscreen` `.minimize` `sidebar` `sidebar.width` `.mode` `.expand` `.collapse` `.density` `.workspace-weight` `.flagged-layout` `.projection.set` `.projection.show` `.projection.delete` |
| Shell holders | `zmx.list` `.screen` `.prune` `.kill` `.kill.pane` `restore.mode` `.capture` `.clear` |
| Clipboard | `clipboard.set` with `text`; there is no command that reads the clipboard |
| App | `action.run` `quick` `quick.type` `.text` `font.inc` `.dec` `.reset` `theme.set` `.list` `config.reload` `keymap.reload` `.list` `.run` `hooks.reload` `.list` |

`tree` names its fields as agterm does. What is worth knowing about them here:

| Field | |
|---|---|
| `foreground` `foregroundShell`, and with `split` in front | The arguments of the program in front of a pane, or the name of the shell when that is a shell. Neither when macOS does not let them be read, as with `top` and `sudo`, nor while the app has no connection to the shell: for a moment after a start, and when the shell is gone until the session is shown. A program that gave itself a title shows that instead. An attached session shows its `ssh` |
| `lead` | `leader` or `follower`, for a pane that a holder keeps: whether [this Mac's window sizes it](#sessions-on-other-macs). Missing for a shell started by a version without it |
| `reconnect` `attachWaiting` `attachEnded` | Of a pane of another Mac that has no connection: `failures` in a row and the `reason`; it waits for its host to start it; it ended there |
| `originPaneID` | The id that pane has on its Mac. In a remote window the session ids are the host's already |
| `operations` of a window's `remote`, `pending` of its sessions | Actions on their way to the host, `pending`, or with an `unknown` outcome |
| `backedByZmx` | Whether a holder keeps the shell, so that it [outlives the app](#shells-outlive-the-app): for a session, all its panes |
| `commandWait` `splitCommandWait` | The pane was made for a command with `--wait`, and stays when that ends |
| `pendingMessages`, `scratchPendingMessages` | Messages not acknowledged yet. For a pane of another Mac, those waiting there at its last report |
| `scratchCwd` `progress` | Also of a scratch terminal out of sight; `progress` has overlays too |
| `quickVisible` | The same in every window |
| `overlayWidth` `overlayHeight` | Points that the program or page of a floating overlay has, without a page's strip |
| `overlaySession` | Of a session with [a panel](#another-session-in-a-panel) over it: the `session` shown, its `panes` with the `id` that `session lead --pane-id` takes and their `lead`, which is `focused`, `axis`, `ratio`, and `titleBar` when it has one |
| `zoomedSurface` | `quick` in every window while the quick terminal fills its screen |
| `pickPending`, `askPending` | The picker open in the window, and its question of the `gui` style. A session has `pick` and `ask` for what is bound to it |
| `canGoBack` `canGoForward` `idleMs` | Of the window; `idleMs` only once there was a key or a click |

`session.overlay.open` and `.resize` take `width` and `height` in points beside `sizePercent`: each sets its axis of a
floating overlay, up to 80% of the session, and counts what the program or page gets, without the page's strip. With a
percent `.resize` starts over from that, alone the two change only their own axis. A picture opened without a size, by
`--image` or a click, has its own: one pixel of it on one of the screen, times `page_zoom`, at least 240 points
wide and never more than 80% of the session.

`quick` with `mode: show` holds the quick terminal: it stays when it loses the keyboard, also when it was on screen
already, until it is hidden, a picker, a `gui` question or the dashboard comes up, or the last window closes.
`surface.zoom` with the target `quick` has it fill its screen. A new one starts in the directory of the session in front, or
at home when that is a session of another Mac and the directory is no folder here or on a network disk.

`pick.open` takes rows as agterm does: `search` is text a query finds and nobody sees, and `status`, `statusColor` and
`statusShape` put a mark at the end of a row. With a `target` the picker opens in the window of that session, whichever
session is selected there, and ends with it. `follow` raises the window and selects nothing.

`ask.open` places its question as agterm does. It lies over its session, or with `pane` or `paneID` over that pane
alone: the other pane stays usable, and the question takes the keys while its pane has the focus, which a click on it
gives. One over a pane is out of sight under the scratch terminal, a zoom or the dashboard, and ends with its pane. One
over the session shows in a zoom too, unlike in agterm. With `style: gui` it is the window's: it takes every key, and
shares its place with `pick.open`, so while one is open the other is refused. With a `target` that has to be the session
on screen, and the question ends when another one comes there. `follow` raises the window and selects nothing. The text
of a question is a field with a caret, a selection, undo and the clipboard; one of several lines grows from 5 rows to
15, and ⌘Return answers there. Without a default button Return presses the first one that is not the destructive one. A
question takes no answer for half a second after it comes into sight, and none from the keyboard for half a second after
it gets the keys other than by a click on it: the key may have been meant for the shell. What is typed goes into its
field at once. `ask.result`, `ask.cancel`, `pick.result` and `pick.cancel` with a `window` know only what was open in
that one, and the last 32 answers of each kind are kept. An answer that comes after the `timeout` is none: the question or
picker is cancelled, as in agterm.

`version` reads `installed` from the bundle each time, so after an update it tells the build that a restart would bring.
A binary from `make build` has no bundle and tells only its version.

Four commands are this app's own: `clipboard.set`, behind `clipboard set` of the command line, which in agterm goes
around the socket; `window.screenshot` with an absolute `path`; `palette.open`, which opens the
command palette on a `query`, or with `list` `themes` the theme list; and `window.input`, which feeds mouse and key events to a window started with
`AGTERM_BLOOD_HIDDEN=1` (tests only), drops things on it or holds them over it, reads and chooses from the menu bar and
the Dock's menu, gives the app folders and an appearance, answers its folder dialog and the one for a file of another Mac,
stands in for an input method with `compose` and `commit`, and reads the dialog of an install or of the first launch
(`picked` answers that one: 1 for the skill, 2 for the hooks, 3 for both, 0 for Later) or what went to the browser or Finder,
which such an instance leaves out.
Such an instance keeps web logins apart from the normal ones, and has a clipboard of its own. It ends when its state
directory is deleted, and a click in the Dock that macOS gives to it starts the app itself.

Refused with the reason: `update.check`, since a build from source has no update feed, and the steps of the original's
own link between Macs, which this app replaces: `zmx.present` `catalog.subscribe`
`session.overlay.job.run` `session.overlay.page.serve` `session.companion.page.attach` `debug.appearance`. So is
`sidebar.panel.attach`, which is for the iPhone app.

## Title bar

It names the session and, when you gave it a name, the window; a session of another Mac has a cloud and the name of its
host behind it. The context of the session follows; without one the high bar shows what its terminal says of itself,
else its directory. On the left is the button for the sidebar, on the right those for the recent sessions, the scratch
terminal, the split, the dashboard and the quick terminal. The pictures show what is on screen and what is only hidden.
A bar with no room for all of it drops the title first, then buttons from the left.

More can be switched on, see [What the window shows](#what-the-window-shows): the workspace's name, the steps back and
forward through the sessions you visited, the overlays, and three more lists. A button with nothing to list is dimmed.

| Button | Its list |
|---|---|
| Recent sessions | The last ten other sessions of the window, as ⌃Tab has them |
| Snoozed sessions | Those of every window and when each is back. The row under the pointer has a button that wakes it, a right click opens the menu of its snooze |
| Attention | The sessions of every window that have a status, as ⌃⇧I has them. The bell is filled and colored while one is blocked |
| Custom commands | Those of `keymap.conf`. Of more than five, the five run most stand over the others; `custom-command-usage.json` in the state directory counts the runs |

A click on a row goes to the session or runs the command. The arrow keys, Return and Escape work too.

`toolbar` in `config.toml`, or Settings ▸ Appearance, sets its size on a Mac:

```toml
toolbar = "compact"   # one line; "normal" is higher and has the context on a line of its own; "hidden" has no bar
```

A double click on the bar beside its buttons does what System Settings ▸ Desktop & Dock has for one: by default the window
takes all the room there is, and the next one gives it its size back.

A hidden bar takes the window's own three buttons with it, and they come back in full screen. The three points at the
top edge still move the window.

## Settings in Ghostty's format

`ghostty.conf` in the config directory has settings of the terminal in Ghostty's format, for this app alone. The first launch
writes it as comments, with the keys that work. A setting is taken from the first of these that has it:

1. `config.toml`, which Settings writes. Delete a key there to leave it to the files below.
2. What the two files below include with `config-file`, the last one first.
3. `ghostty.conf`.
4. Your own Ghostty config, with Settings ▸ Behavior ▸ Use my global Ghostty config, or `use_ghostty_config = true`. It is
   the first of these that is there: `~/.config/ghostty/config`, `~/Library/Application Support/com.mitchellh.ghostty/config`
   (macOS) and `ghostty/config` in `XDG_CONFIG_HOME`.

`font-family` is the exception, as in Ghostty, where more lines of it name fonts to fall back on: of the files in 2 to 4
the first line that is read counts, and they are read from 4 up to 2. An empty `font-family =` before yours clears what
came earlier.

| Settings | Keys |
|---|---|
| Colors, which win over the theme | `theme` `background` `foreground` `cursor-color` `cursor-text` `selection-background` `palette` (0 to 15) `split-divider-color` |
| Look | `background-opacity` `background-blur` `unfocused-split-opacity` `window-padding-x` `window-padding-y` `cursor-style` `cursor-style-blink` |
| Text | `font-family` (the first one) `font-size` `font-feature` `adjust-cell-width` `adjust-cell-height` (as a share, such as `10%`) |
| Input and clipboard | `keybind` (for the actions this app has) `macos-option-as-alt` `mouse-scroll-multiplier` `copy-on-select` `right-click-action` (`paste` or `ignore`) `clipboard-read` `clipboard-write` |
| Shells, for new terminals | `command` (the path of a shell) `env` `term` `shell-integration` `scrollback-limit` |
| Other | `title` `confirm-close-surface` |

An empty value brings the default back. `palette`, `env`, `keybind` and `font-feature` add up over their lines. A
`background-blur` of `macos-glass-regular` or `macos-glass-clear` is the translucent window of Settings, and any other
value turns that off: `true` or a number blurs instead, `false` and `0` do nothing more. No `env` line changes
`TERM_PROGRAM`, `TERM_PROGRAM_VERSION` or a variable that begins with `AGTERM_` or `DYLD_`. A line with a mistake
changes nothing, save that an amount out of range, such as a font size, becomes the nearest one in it, and the others
count. While `ghostty.conf` cannot be read, a reload leaves what it said before. While any of the files cannot, a link
to one leads to nowhere, one included without `?` is missing or the config directory is away, a reload makes
`clipboard-read` and `clipboard-write` no looser, and after a start programs have to ask, unless a `config.toml` that
can be read says otherwise. While `config.toml` is a link to nowhere, Settings saves nothing into it and says so.

**File ▸ Edit ghostty.conf…** opens the file as Edit Keymap… does, and applies it when it changed. **Reload Config** and
`agbloodctl config reload` read all of the files again and answer how many mistakes there are, `config.toml` included.
Then, and when the app starts, a notification says so, and Settings ▸ Key Mapping lists them. After them it lists what
Ghostty knows and this app does nothing with; that is not counted, as a config written for Ghostty is full of it. A
reload gives every terminal the font size of the settings again.

Import from Ghostty in Settings ▸ Behavior is another thing: it copies the settings that `config.toml` knows into that
file once, from the same Ghostty config and what it includes, by the same rules as above. That file then has every key, so
what `ghostty.conf` says of the same settings counts no more. What Ghostty has no setting for stays as it is, and so does
`clipboard-write` without a line for it. Settings lists what could not be copied.

## What the window shows

Settings ▸ Interface has a switch for each part of the title bar and the sidebar, and Settings ▸ Notifications one for the
attention button. In `config.toml` they are two lists, of what is hidden although it shows by default, and the reverse:

```toml
hidden_elements = ["split", "sessionIcons"]
shown_elements = ["workspaceName", "backForward"]
attention_button = true
```

| Where | Shown by default | Hidden by default |
|---|---|---|
| Title | `sessionName` `windowName` `sessionContext` `remoteHost` | `workspaceName` |
| Title bar | `sidebarToggle` `recentSessions` `scratch` `split` `dashboard` `quickTerminal` | `backForward` `snoozed` `overlayToggle` `customCommands` |
| Sidebar | `newWorkspace` `newSession` `flaggedView` `focusFilter` `workspaceAddSession` `workspaceIcons` `sessionIcons` `workspaceChevrons` `sessionProgress` | |

What is hidden still has its key, its menu item and its command. The marks go with the icon that carries them: that a
workspace is in the focus filter, that a session is split or on another Mac, and a tint of the icon alone. A lost connection
is then told by the tip of the name. A switch flipped in the settings drops names from its list that this app does not know.

## Appearance

Settings ▸ Appearance, or `config.toml`:

| Key | Values | |
|---|---|---|
| `theme` | a name, `light:NAME,dark:NAME`, or `""` | One theme, or one for each appearance of the system: the terminals change with it. `""` is for the default colors, those of Blood Dark |
| `cursor_shape` | `default`, `block`, `bar`, `underline` | The cursor until a program picks a shape of its own, and again after it takes that back. `default` is a block. `cursor_blink` says whether it blinks |
| `background_opacity` | `0.1` to `1.0` | How much of the desktop the terminal covers. The desktop itself shows only with `glass` or `background_blur` |
| `glass` | `false`, `true` | "Translucent window": the glass of macOS behind the terminal |
| `background_blur` | `0` to `100` | Shows the desktop blurred this much, in place of the glass. It needs a `background_opacity` below `1.0` or `glass`, and has no effect in full screen |
| `ignore_reduce_transparency` | `false`, `true` | While System Settings ▸ Accessibility ▸ Display has "Reduce transparency" on, windows are opaque, whatever the three settings above say. With `true` they stay as set, save that macOS then has no glass: the bare desktop shows in its place, and `background_blur` softens it |
| `sidebar_tint` | `0` to `10` | `5` is the usual shade, a little off the terminal. Below it the sidebar is lighter than the terminal, above it darker |
| `sidebar_font_size` | `9` to `20` | Points. The rows grow with it, the icons do not. The tree of a [Files page](#files) and the list of files in a review of a diff have this size too, that list at a page zoom of 100% |
| `interface_font_size` | `9` to `20` | The same for palettes, pickers, the ⌃Tab switcher and the lists of the title bar, whose panels grow too |
| `unfocused_split_opacity` | `0.1` to `1.0` | "Inactive pane and backdrop opacity": how much is left of the panes of a split beside the one in focus, and of the whole session behind a floating overlay |

⌘+, ⌘− and ⌘0 change the size of the text in the terminal in focus and in no other. `font inc`, `dec` and `reset` do
that for the session that `--target` names, in its first terminal, or with `--pane right` or `scratch` in that one;
`tree` has the sizes as `fontSize`, `splitFontSize` and `scratchFontSize`. The size of the first terminal is saved with
the session, and a new split, scratch terminal or overlay starts from it. ⌘0 and `reset` go back to the size in the
settings. A change of that one, and Reload Config, give it to every terminal, those of closed windows too. In a
dashboard with a size of its own the keys and `font` change the size of the cell, see [Dashboard](#dashboard).

**Select Theme…** in the View menu and the palette, or `select_theme` in `keymap.conf`, lists the themes with a search. The
terminals show the selected one at once; Return keeps it, and any other way to close the list brings the old one back. While
the terminals follow the system, the list changes the theme of the appearance on screen, and `theme set NAME` the light one,
as in agterm. There are over 800 themes: the collection that agterm has and this app's own, which win where both have a
name. Settings ▸ Text lists for `font_family` the installed fonts whose letters are all of one width.

The page has two more, which their commands set too: the density of the sidebar (`sidebar density`) and how heavy the names
of workspaces are (`sidebar workspace-weight`). The selected row has the selection color of the theme, tinted
like the sidebar, and closer to the sidebar's while another window is in front.

## Sidebar

The pointer over a workspace brings up a "+" that opens a session there. Rested on a row or a button for a second it
gets a tip, and from there the next one shows at once: a name or an info line that was cut, the status, the progress and
whose it is, what a button does and its keys. The bar under a name is the progress of the terminal on top: an overlay's, else the scratch terminal's, else the
focused pane's.

A split session shows how it is split, also while the split is hidden; a workspace in the focus filter has a heavier
icon. A folded parent keeps its own status, and a stack beside it takes the color of the most urgent companion inside.
In the flagged view, the dashboard and the palettes that list sessions a companion is called `parent › companion`.

Flagged sessions have an order of their own: a new flag goes last, and a drag in the flat flagged view or `session flag
move` puts a session elsewhere. A remote window has its order on this Mac.

`session info --markdown` takes bold, code, links without their target, and `^[text](color: "green")` or `^[text](dim:
true)` for the twelve colors of a tint.

Two buttons at the end of the footer turn the filter of focused workspaces and the flagged view on and off. Each is dimmed
while there is nothing it could show.

A double click on a session, or on the name of a workspace, or **Rename** in its menu, opens the name for typing in its
place. Return, Tab, a click elsewhere or any other command keeps what was typed; Escape drops it. When the row moves,
the typing goes on in its new place, also in the middle of a word of an input method. An empty name brings the
automatic one of a session back. When the sidebar is hidden or has no such row, a dialog asks instead. A click on a
workspace's icon or arrow folds it at once, one on its name half a second later, when no second click came.

A session that comes on screen, or is made, in a folded workspace or under a folded parent opens it on screen, and it folds
again once the selection leaves. What is saved, and `collapsed` in `tree`, stays folded; `session select --no-reveal` leaves
the sidebar as it is. **Collapse Workspaces** and `sidebar collapse` fold all but the current workspace.

While the filter of focused workspaces is on, a new workspace joins them, unless it is made with `--collapsed`. Going to a
session outside of them, by a key, a command, or because the one on screen closed, turns the filter off and keeps the set.
`workspace go`, ⌘1-9 and the steps between sessions stay inside. `workspace go` and `workspace select` go to the first
session of a workspace.

Sessions need no workspace. **New Top-Level Session** in the File menu and the palette, `new_root_session` in
`keymap.conf`, starts one outside of all: these stand above the workspaces, without a heading. **Move to ▸ Top-Level
Sessions** in a session's menu, or a drop on the upper edge of the first workspace, takes a session there. For commands
they are the workspace `root`: `session new --workspace root`, `session move root`, `workspace focus --target
root`; selecting, renaming, moving, folding, tinting or deleting it is refused. `tree` lists it last, with `root` set and
an empty name. `workspace go` passes it by. A window opened from one whose selected session is a top-level one starts with
such a session, else in `workspace 1`.

Any workspace can be deleted. A window never stays without a session, so with the workspace that holds all of them a new
session starts first, in the workspace used last of those that stay, else outside of any. In agterm the window stays
empty. Undo brings the deleted workspace back beside that session.

A ⌘-click adds a session to the selected ones or takes it out, a ⇧-click selects all rows up to it, and a plain click,
a key or a command that goes to another session selects that one alone. The last one clicked is on screen. A right click
on one of several selected sessions opens a menu about all of them: clear or set their status, move, flag, snooze, tint
and close them. The close asks once, names up to three of the companions that go too and counts the rest, and one ⌘Z
brings all back. A right click on another row is about that row alone. **The keys, the menu bar and `keymap.conf` act on
the session on screen, not on the selection**: ⌘W closes one. A script finds the selected ones in `sidebarSelection` of
`agtermctl tree --json`.

A drag of a selected session takes all of them along, in their order: beside a session, into a workspace, or onto a
session, whose first companions they become. Several dropped on another session's companion go below all of that session's.
A companion among them moves with its parent or with other companions, not together with other sessions. The drop does
nothing where not all of them can go. In the flagged view a drag of one or of several changes no session's parent.
`session.move` with several targets moves those that can go and tells in `affected` how many did. In a remote window the
host gets the steps of a drop or of a menu item one after the other. The first it refuses ends a drop; the menu goes on
with the other rows.

Folders dropped from Finder on the sidebar open as sessions, up to 20 at once, in the workspace under them. Below the last
row that is the only one the focus filter shows, else the current one. Files among them are left out. The flagged view, a
projection and a remote window take no folders.

A session or a folder dragged over a folded workspace unfolds it after 0.65 s. Moved off or cancelled, it folds again;
what is dropped into it leaves it open.

A right click on a row opens its menu, whose items stay as they were when it opened. For a session: move it to a
workspace, a companion under another session, snooze it, or choose the color it is tinted and whether its icon, its name or
both take it. For a workspace: flag or unflag all its sessions, and tint it. The arrow keys go in and out of the submenus.
**Reveal in Finder** opens the directory of the focused pane, and is dimmed when that is gone or on another Mac.

## Behavior

Settings ▸ Behavior, for the scroll speed Settings ▸ Terminal, for `session_info` and
`sidebar_active_window_only` Settings ▸ Interface, or `config.toml`:

| Key | Values | |
|---|---|---|
| `new_session_directory` | `current`, `home`, `custom` | Where a session from ⌘T, a menu or a "+" starts: in the directory of the terminal in focus, at home, or in `new_session_custom_directory`, which may begin with `~`. In a remote window the directory is one over there, and the one in focus is that of the host when this Mac does not know it. A shell that cannot start in its directory starts at home instead, with a message, and runs nothing there. A new window starts in the directory of the terminal in focus whatever is set here, and a companion in that of its session |
| `new_session_placement` | `end`, `after-current` | At the end of its workspace, or after the selected session and its companions when that is in the workspace |
| `confirm_close` | `true`, `false` | Whether closing a session or a workspace asks while a shell in it runs, idle or not, and closing or deleting a window whenever it has sessions, also one of another Mac |
| `confirm_quit` | `true`, `false` | Whether quitting asks while a shell runs, idle or not. Without this line quitting goes by `confirm_close`; changing that in Settings first writes this line, so that quitting stays as it is. "Don't ask again" in the question turns it off |
| `close_undo` | `true`, `false` | Without undo a closed session's shells end at once. It is still among the closed sessions. In a remote window the host's setting says whether the shells wait, and the one here whether Undo Close is offered |
| `scroll_speed` | `1` to `10` | How many times further a wheel or a trackpad scrolls, in the history and in programs that follow the mouse. Those get at most 16 lines at once, which a notch of a wheel reaches at `6` |
| `workspace_click_folds` | `true`, `false` | Off, only the mark, the icon and the menu of a workspace fold it |
| `session_info` | `always`, `flagged`, `off` | Where the line of `session info` shows: in every view, or in the flagged view only. The line stays set, and trouble with a connection always shows |
| `sidebar_active_window_only` | `false`, `true` | The window that comes to the front shows its sidebar and the others hide theirs. A click that brings a sidebar back with its window does nothing else |
| `quick_terminal_size` | `0`, `40`, `50`, `60`, `70`, `80`, `90` | Percent of the screen's width and height; `0` is a size of its own. It counts from the next time the quick terminal shows |

The page has two more, which their commands set too: what a start restores (`restore mode`) and how the flagged view
lists sessions (`sidebar flagged-layout`). A request to the control socket keeps to what it says: without a directory
`session new` starts in that of the terminal in focus, and it goes to the end. Its `--cwd` may begin with `~`,
and `agbloodctl` takes a relative one from the directory it is called in, save with `--remote`. The program of `session overlay
open` starts in the directory of the session's left pane, or in that of `--cwd`, read in the same way. Both refuse a directory
that cannot be used, `session new` only with a `--command`.

## Notifications

A program asks for one with OSC 9, 777 or 99, a script with `agtermctl notify`. Without a title it has the session's
name. A click goes to the session it came from. Each one raises the session's unseen count, on its row, its workspace
and, for all windows together, on the Dock icon (99 at most), and sends a `notify` event, which runs `notify` hooks.

Of the programs' notifications those less than a second after the last one are dropped, whatever session they come from,
and for five seconds one that only repeats it. `notify` has no such limit.

What programs send while the app is closed waits with their shells, the last 16 of each pane, and counts at the next
start, all of it and without a sound.

The pane you type in posts none, except through `notify`. A snoozed session shows no banner and its count is in no
total until it wakes; `tree` reports it as `unseen` all the same. Coming to a session, its other pane or its window
clears the count and takes its notifications out of Notification Center. A key clears the count alone, and
`session type` leaves it.

A custom command or a hook that fails while the app is in the background posts a notification, a hook once until it
succeeds or the hooks are reloaded. Lines of `keymap.conf` or `hooks.conf` that were not taken post one at the start and at
each reload, in front too.

macOS asks once whether AgtermBlood may notify, and notifications wait for the answer. If it is no, `notify` says so in
`result.text`, and so does Settings ▸ Notifications, which leads to the place in System Settings. That page, or
`config.toml`, has the rest:

| Key | Values | |
|---|---|---|
| `notification_banners` | `true`, `false` | Without banners the counts and events stay, and `notify` says that it posted none |
| `notification_badges` | `true`, `false` | Whether counts show on rows and the Dock icon. They are kept meanwhile |
| `attention_button` | `false`, `true` | "Show attention indicator": the bell in the [title bar](#title-bar) |
| `badge_reset` | `first-key`, `enter`, `never` | Which key typed in a session clears its count |
| `dock_bounce` | `off`, `once`, `until-focused` | How the Dock icon bounces for one that comes in the background, with banners off too |
| `notification_sound` | a system sound, `""` | What the banner of a session plays; that of a failed command or hook is silent |
| `snooze_wake` | `never`, `while-blocked`, `on-blocked` | How a new snooze wakes when it is not told, see [Snoozed sessions](#snoozed-sessions) |

## Agent status

`agtermctl session status` marks a session `active`, `completed` or `blocked`, with `--color '#rrggbb'`, `--shape` and
`--blink` if wanted. Under Reduce Motion nothing blinks. Each pane has its own status: the row shows the one that is
blocked, else the last report, and goes back to a pane still at work when another is done. Selecting the session puts
the focus into the pane that waits.

Typing in a pane ends its `blocked` or `completed`; Esc and Ctrl+C also end its `active`. `session status idle` without
`--pane` clears the whole session. A status set again with nothing new sends no event. A session with an open
[review](#reviews) is `blocked` until that ends, whatever its panes report.

Settings ▸ Status, or `config.toml`, changes how all this looks and works:

| Key | Values | |
|---|---|---|
| `status_active_color`, `status_blocked_color`, `status_completed_color` | `"#rrggbb"`, `""` | What a status without `--color` looks like. Settings offers twelve colors, the file takes any |
| `status_active_shape`, `status_blocked_shape`, `status_completed_shape` | the names of `--shape` | The same without `--shape` |
| `blocked_sound` | a system sound, `""` | Played when a session becomes `blocked` and the call names no `--sound` |
| `status_reset` | `first-key`, `enter`, `never` | Which key ends `blocked` and `completed`. With `enter`, Esc and Ctrl+C end `blocked` too |
| `attention_includes_active` | `false`, `true` | The next and previous attention session may also be an `active` one |
| `attention_across_windows` | `false`, `true` | `next_attention_session` and `previous_attention_session` go through all windows. `session go` stays in its own |
| `auto_follow_seconds` | `0`, `5`, `10`, `30`, `60`, `300` | After so long without a key or a click the window goes to the session `blocked` longest, once per wait |
| `auto_follow_from_active` | `true`, `false` | Whether it also leaves a session whose agent is at work |

Auto-follow never leaves a `blocked` session, and does nothing while the settings, a palette, the switcher,
a list of the title bar, the dashboard or a zoomed pane is open, or while an input method has unfinished text in a terminal or in
the field of a question. A block you snoozed is
not followed. From the quick terminal the attention keys step in the window behind it.

## Snoozed sessions

`agtermctl session snooze --for 4h` puts a session and its companions away until then: no row, no sound, no banner, no
count. Next, previous, back, ⌘1-9, the attention keys, auto-follow, a workspace that is selected and a session that
closes pass by the snoozed ones. Snoozing the session on screen goes to the most recent one that is left; when there is
none, it stays there. To open a snoozed session from a palette, a notification, the dashboard, the switcher, a recent
list or with `session select` ends its snooze, and its parent's; one that shows while it is blocked keeps it.

`--wake`, or `snooze_wake` in the settings, says what happens when the session becomes `blocked`:

- `never`: nothing. This is what a new snooze does unless told otherwise.
- `while-blocked`: it shows and alerts for so long. The session on screen keeps its row until you leave it.
- `on-blocked`: the snooze ends.

A session that is blocked when it is snoozed waits for the next time, also when it is on another Mac and the link to it
is lost meanwhile. A companion without a snooze of its own goes by its parent's: it shows with the parent beside it, or
brings the parent back. `tree` reports `snoozeWake`, `snoozeShowing` and `snoozeEffectiveUntil` for both, `snoozedUntil`
for a snooze of its own, and the setting as `snoozeWakeMode`. What is created or moved under a snoozed parent is away
with it.

A snooze is this Mac's own. In a remote window, and on a row from another Mac, it puts the session away here only: that Mac
goes on showing it and alerting there, and needs no connection for it.

## Shells outlive the app

Every session's shell runs under a small process of this same program (`agterm-blood __hold`), so it goes on
when the app quits, crashes or is replaced, and the next start finds it again with its history: as many lines as
`scrollback_lines` says, however wide the window is, up to 1 GiB for a terminal. A holder packs old history a few seconds after it was written.
A pane that was narrow when it got its history, and so has fewer lines, asks for all of it again half a second after it
was made wider; if you are scrolled up, select text, search or run a full-screen program then, it waits until you are done.
Pictures and prompt marks in the old history are gone then, as after a restart of the app.
The app connects to these shells by itself after a start, a few at a time, so a session can be read and typed into
before it was ever shown; one whose shell is gone starts a new one when it is shown, and is `not realized` until then.
A `completed` status comes back too, if the shell it was reported from still runs; `active` and
`blocked` do not, but for the block of an open [review](#reviews).
A new terminal is there before its shell is: what you type, paste or send with `session.type` until then waits and reaches the shell
once, in order. When a script opens many, four shells start at a time. One whose process does not start within two seconds runs without
it, and so ends with the app; if its directory is gone by then, it starts at home, and what was typed for that directory does not run.
`session.restart`, `session.companion.duplicate`, `clipboard.set`, `zmx.screen` and a panel over a session wait up to about two seconds
for the shell they are about, and the other `zmx` commands for all that start; `tree` names no program of it yet.
Closing a session ends its shell. A scratch terminal outlives the app too: after a start it is hidden, and shown again it
has its history. Overlays and the quick terminal end with the app. `AGTERM_BLOOD_HOLD=0` turns this off, for scratch
terminals as well: then a start brings none back.

When the shell of a session with companions exits, a fresh one starts in the same pane and directory, and the companions
stay. Another Mac that shows the session connects to the new shell. A fresh one that ends within two seconds closes the
session with its companions; Open Recent has them. Without companions the session closes, and of a split the other pane
stays.

A new shell starts where the program in the terminal says it is (`OSC 7`). On a disk of another machine, and in a folder that is
mounted or fetched on demand, that counts only when macOS says too that a program of this terminal is there: text alone, such as
from a program on another host, sends no shell to a server. The programs in tmux, screen and zellij count for the terminals
that show one of these. macOS does not say where a root shell is, so a network disk counts only from the user's own programs.
On Linux the word of the program is enough.

With `quick_terminal_hotkey` set the app stays without a window, and keeps a shell for the hotkey. When that shell ends within two
seconds of its start and no window is open, the app quits.

A closed session stays in `recent.list` (the last 20, and any whose shells still run). Unless `close_undo` is off, the
shells of one that you close in the app keep running for 15 seconds, and `session.undo` or `recent.open` brings them back;
after that a reopened session starts new ones. As in agterm, a script has to ask for this: `session close` and `session
terminate` end the shells at once, with `--undoable` they wait and the answer has an `undoID`. Several sessions that one
command closes always wait and come back together: `session.undo` takes the id of any of a window and shows the one that
was on screen, `recent.open` brings them all back and shows the one it names; later it opens that one alone. A companion
that closed with its parent comes back by the parent's id. A final close of the last session ends its shell although the
app quits with it, and the next start does not open that session.

A deleted workspace, an empty one too, is one entry of kind `workspace` with all its sessions; rows of other Macs keep
entries of their own. Reopened it brings back its name, tint and place in the focus filter, stands last, and shows the
session that was selected in it. If it is there again, it takes in the sessions it misses. `workspace.delete` from a script
is final too; a workspace deleted in the app comes back with one undo, and until the time for that is over it goes where it
was, also from the list.

A session comes back in the window that has its parent or its workspace, else in the one named by `--window`, else in
the one it was closed in, else in the one in front; never in a remote window. Its scratch terminal comes back only while
its shells still run, and its overlay never does. After a close the last used session of the same workspace comes on
screen, if the sidebar shows one there, else the last used one that it shows anywhere.

`zmx.list` shows these processes, `zmx.screen` prints one's screen without joining it, and `zmx.prune` ends the
ones no pane belongs to. There is no server to restart, so `zmx.reset` is refused.

After a reboot the shells are gone. A pane shown again then gets a new shell, which runs the line pinned with
`session.restore`, else the program that was in front when the app last looked: every five minutes and at quit.
Programs named in `restore-denylist.conf`, one a line, never run again by themselves; without the file these are
`tmux`, `screen` and `zellij`. A program gets back the variables named in `restore-envlist.conf`, one a line, with the
values it was started with; without the file these are `CLAUDE_CONFIG_DIR` and `CODEX_HOME`, so that Claude Code and Codex
come back with the account they had, also when `session.restart` or the copy of a companion runs them again. The new shell has the
values in its environment, and its line has only the names: `/bin/sh -c 'export CODEX_HOME="${AGTERM_KEPT_CODEX_HOME?}"; exec "$0" "$@"' codex`. Taken from
the history into another shell, that stops with an error. The values are not in `tree`, in replies or in errors, but in the state file as plain text, which only you can read, so name no
variable that has a token. A program is not started again, rather than with another account, when its variables are over 4096
bytes together or no UTF-8. macOS does not tell the variables of its
own programs, such as `/usr/bin/vim` and the shell that runs a script, so these come back without them. Names that a shell
or the loader uses itself, such as `UID`, `PATH` or those with `DYLD_` in front, are left out. Both files are read when the app starts. `restore.mode` picks what the next launch does: `live` as above, `rerun` keeps no shells and starts the programs
again, `none` does neither.

Claude Code comes back to the conversation it had, not to the command it was started with: `claude`, `claude -r` with a pick
from the list and `claude --resume ID "text"` all run again as `claude --resume` with the id of the conversation that was
open, also after `/clear` or `/resume`, in the folder of that conversation. When the line names something from the folder the
program is in, such as `--add-dir ..`, it stays in that one. Other options stay. What chose the conversation goes (`-r`, `-c`,
`--session-id`, `--fork-session`, `--from-pr`, `--teleport`, `-w`), and so does a first message, also one of `--prefill`:
nothing is sent. Claude Code goes back by itself to the worktree a conversation is in. `session.restart` does the same, and the
copy of a companion gets a conversation of its own that starts as this one (`--fork-session`), since two programs in one
conversation lose each other's messages.
The app finds the conversation in `sessions/PID.json` in the folder of the account, as Claude Code 2.1.358 writes it. That
file is no documented interface: when it is missing or looks different, the line runs again as it was started. So it does as
long as nothing was said in the conversation, though a first message that was sent before a `/clear` is left out; with
`claude -p`, `claude mcp` and other commands; with an option this app does not know and a word behind it, which may be its
value or a message; when all arguments are empty, as a program leaves them that writes a title over them; and when
`CLAUDE_CONFIG_DIR` is set but missing in your `restore-envlist.conf`. In these cases the copy of a companion runs the line as
it was started too, and with an id in it both are in one conversation. A line pinned with `session.restore` and
`restore-denylist.conf` win.

## Sessions on other Macs

A session of another Mac that runs agterm-blood opens here as a row with a cloud: the same shell, shown in both
places. List the hosts in `remotes.conf` in the config directory, one ssh destination per line with an optional
label, then press ⇧⌘R or right-click a workspace ▸ Attach Remote…, pick New Remote Session… in the command
palette, or use the CLI:

    agtermctl zmx tree studio.local
    agtermctl zmx attach studio.local SESSION --companions
    agtermctl session new --remote studio.local

- The list to pick from says where each session is, its context, folder and programs, and has its status mark. A session
  brings its companions along; a companion picked by itself comes alone, or under its parent if that has one row here. A
  page that is a companion is not in the list: it comes with its parent.
- ⌥⇧⌘R, **File ▸ Attach Remote Attention…** or `attach_remote_attention` in `keymap.conf` lists only the sessions there
  that have a status: first the blocked ones, then the active, then the completed.
- `zmx tree` lists the sessions in the order of the sidebar, with pages (`content`), scratch terminals (`scratch`), the
  look of a status (`statusColor`, `statusShape`) and the program in front of each pane (`foreground`, up to 4 KB of its
  arguments; none while a shell waits for a command).
- ssh has to log in without asking: a login that needs a password, a passphrase or a word about a host key fails, and
  the pane shows ssh's message. The same goes for a jump host. The host needs `agterm-blood` in `~/.local/bin`,
  `/usr/local/bin` or `/opt/homebrew/bin`, or `AgtermBlood.app` in `/Applications` or `~/Applications`.
- Name, status with its color, shape and blinking, context, info line, HUD and progress bars show here too. An info line
  or a HUD of this Mac goes before the host's, and a HUD leaves when its time is over there. One over a pane lies over
  the same terminal here, on whichever side that stands, or over the whole session when it is not on screen; over a
  terminal of this Mac it always has its frame.
- One window at a time leads in a pane: the terminal has its size, and only it types. The others show a cover, "In use
  from another Mac" or "In use on the Mac it runs on". Any key or a click there takes the lead, and that key does not
  reach the program; the next one does. `session lead` does the same. A pane whose connection is made again stays
  covered, "Reconnecting…", until the host says who leads, and a key there takes the lead then. A scratch terminal, and
  a pane whose host never said so, show themselves at once. Attaching a session, opening a remote window, and what you
  create, reopen, split or restart from here take the lead at once. A connection that comes back, also after one that
  was lost while it asked for the lead, a restarted app and a reopened window take back only a lead they had, if nobody
  used the pane since. Who leaves gives the lead to whoever still watches. A Mac that sleeps or drops off the net keeps
  it until its ssh connection ends or somebody else takes it, whichever is first. On the Mac the session runs on
  `session type`, `session text` and `surface cursor` work under the cover as well, elsewhere they are refused. A shell
  started by a version without this knows no lead: there the terminal has the size of whoever typed last, until it is
  restarted.
- Each notification of the session counts here once: through the pane, or by that Mac's next report when the pane was
  not connected, still logging in or has ended. Those sent before the row was attached, or while the whole link was down, do
  not count. A row closed here and brought back counts what came meanwhile, as long as the link stayed up: the
  last row from a Mac keeps it for its undo time. A shell started by a version without these
  numbers has none until it is restarted: its banner comes at once and its count with the next report, also when that
  Mac did not count it.
- A split opened, closed, hidden, shown, turned or swapped there changes here as well; the divider and the focus stay
  yours. Hiding, showing and turning it here does the same there and needs the connection. A pane closed here stays
  away until you split again.
- A companion made there later comes under the row by itself, without being selected. One you close here does not come
  back, nor does one that was there when you attached the row without it.
- A new name, a cleared status and a badge seen here go to the other Mac too. Selecting the row or typing in it ends
  its status when that would end it there. A rename needs the connection; an empty name brings back the automatic one.
- When the connection drops, the row's cloud is slashed, the line under it says why, and the pane keeps its last
  screen under a panel with ssh's own message. It connects again by itself after 1, 2, 4, 8 and 16 seconds, then every
  30, and after eight failures about every five minutes; when the display wakes or the network changes, at once. So does
  any key, a click on the panel or right-click ▸ Retry Connection. A pane that alone lost its connection comes back at
  that Mac's next report, some ten seconds later. `tree` has the same under `presentation`. Trying again never
  starts a second login beside one that is under way. A try waits 30 seconds for the first answer of
  the other Mac. A connection that says nothing for 40 seconds is made anew.
- When the ssh agent refuses to sign, as after a declined Touch ID prompt or one it gave up waiting for, nothing is
  tried again until you ask. A prompt nobody answers for two minutes counts as a lost link and is tried again on the
  schedule. When only the own login of one pane or overlay was refused, the others go on, but that Mac is not told of
  badges and statuses seen here, nor of a split hidden or shown, until you ask or the connection is made anew.
- Closing the row here ends nothing there; closing the session there closes the row, at once or when its undo time is
  over. `agtermctl session close --terminate` closes it there too, and the row goes when that Mac confirms. It can be
  undone only there, with `--undoable` and within its undo time. When a whole window is closed there, the rows of its
  sessions stay, and so do their shells.
- `session new --remote` takes `--cwd`, `--command`, `--no-select`, `--origin-window` and a workspace there. It refuses
  `--name`, `--wait`, a tint and a place.
- What is made from such a row is made on its Mac: a duplicate, which comes right after it here, a new companion, a
  companion's copy and the scratch terminal, which shows and hides in both places. A tint given with it is this Mac's own.
  `session restart` ends and starts the shell there and wants the pane named, with `--pane left|right` or `--pane-id`; the
  pane here connects again at once and takes the lead. All of this needs the connection: nothing starts here instead, and
  when that Mac gave no answer a message says that nobody knows whether it was done. Nothing is asked twice, and a
  request that gets no answer ends with an error after a few minutes.
- A question (`ask open`) or a picker (`pick open`) for a session shows on the attached Mac that leads the pane it is about,
  or the main pane when it is about the session, and says "Asked by HOST" there. Where no attached Mac leads, the first one
  that attached the session has it, and when the pane is used on its own Mac it stays there. An open one follows the lead,
  and what was typed or chosen in it so far does not come along. The answer goes back to the caller as always; Escape is an
  answer too. When the session has another question on that Mac already, the question is back where it was asked. When the Mac
  goes away, the next attached one has it, or it is back too; without a place there it ends as cancelled with the reason
  `presentation-lost`. On a Mac with `--serve` it waits until another one can show it. A Mac that says nothing for 30
  seconds counts as gone, one whose ssh ends at once.
- Such a question does not come up while you type, only a second and a half later, nor while you give a session its name
  or have Find open in the pane where you type. A `gui` one waits until its session is on screen, a picker until any
  session of the same Mac is, and both for the end of another dialog and until you leave the quick terminal. A message says that something waits, at most every 30 seconds per Mac. A picker that comes
  up by itself takes no answer for half a second, as a question does.
- What you type for one Mac does not go to another: no question comes up over a program that runs on this Mac, such as
  an overlay over a session of the other one. One that is out of sight there goes down again, with what was typed in it.
- None comes up by itself while a page is on screen with its session, over all of it or in one pane, nor for a second and a
  half after a page lost the keyboard. A strip over the page says who asks and what, and all you type goes to the page,
  until you click **Show** there: then the question lies over the page and has the keys. A click counts only for the strip as
  it is drawn, and not in the first half second after it came, moved or changed. When something else comes on screen under
  the question, as when the page closes, a pane is zoomed or the scratch terminal opens, it goes down with what was typed in
  it, and waits again. A question about one pane has no strip while the scratch terminal hides that pane or anything is
  zoomed. Nor has one that would lie over a pane with a page of this Mac, or one about the whole session while such a page
  has the keyboard: there the message that something waits shows over the page.
- While you are in a page over such a session or have Find open there, or were in the page until a second and a half ago, what
  its Mac does to the scratch terminal and the split waits for a later report, so that no terminal comes in front and gets keys meant for the page. A
  scratch terminal that you ask for there comes at once, unless you used the page since, and a new split then opens beside
  the page without the keyboard. A page of that Mac that you type in is hidden or closed by it only after a pause of as long.
  When it takes away the page that you are in, or the pane or the session under it, or the page closes itself, what you type,
  paste or drop in the next second and a half goes to no terminal, and a click in the first half second types nothing there; a
  later one or a shortcut that does something else ends that. A session that you asked for there does not come in front of a page that you went to since, and a remote window
  that does takes no keys for as long.
- One Mac has at most 16 questions and pickers open here. One whose request is over 128 KB stays on its Mac.
- In `tree` a question or picker has `remote` where it was asked and `replica` where it shows, with `waiting` while it has
  no place there yet. A pane has `remote` when the next one goes elsewhere, and a session has `presenters`, the rows on
  other Macs that show it. The sound for a new blocked status plays on the same Mac as a question about the pane would show,
  and only there: it is that Mac's own setting, so with none set there it is silent. A sound named with `--sound` always plays on the session's own Mac.
- The program of `overlay open` for such a session shows on the Mac that a question about it would go to. It runs on the
  session's own Mac, in the directory and with the variables it has there, and starts when the other Mac shows it. That Mac
  hears that there is an overlay, and never the command. The session on its own Mac stays uncovered, its place is taken, and
  `overlay result`, `close` and `resize` go on working there. `text`, `copy`, `hide`, `show`, `toggle` and
  `session progress` for it answer `overlay is shown on another Mac`; a bar that the program itself writes shows there.
  What the app opens itself, as the editor of File ▸ Edit Keymap…, stays on its own Mac.
- An overlay stays on the Mac that has it, also when the lead moves. It ends when it is closed on either Mac, when its
  ssh ends, with its session or pane, or when the app on the session's own Mac ends. Then `overlay result` says `overlay
  ended: canceled`; `launch-failed` means that it did not start, and `unknown` that nobody can say. It goes on while
  only the link between the two apps is made again.
- The answer to `session.overlay.open` with a program names this opening in `overlayID`, and `overlay result --overlay ID` gives its exit
  status, whatever became of its place: `--block` waits by it. The app knows the last 256 that ended. By session and pane, `overlay result`
  tells of the last program there.
- An overlay from another Mac opens over terminals of that same Mac only, when you have not typed for a second and a
  half, and not while Find is open there. While the session has a page open that is not hidden, over another overlay, or beside a split of this Mac, it
  waits. One that is open already and would get the keyboard as a page loses it goes out of sight until no page is open
  there. When nobody has shown it for 30 seconds, or its ssh failed, it opens on the session's own Mac. With `--serve` it
  ends there as `launch-failed`, but waits as long as no Mac is attached, or the one that has it waits for a place. One
  Mac has at most 16 here, and they open half a second apart, later each time when its ssh fails. After a login that you
  declined none opens here until you ask. `--follow` neither selects the row on another Mac nor raises a window there.
- In `tree` such an overlay is in the list `remoteOverlays`, with its `pane` and `sizePercent`: on its own Mac as long as it
  has its place, and with `replica` on the other one while it waits. `waiting` means that it is not open yet.
- [Another session in a panel](#another-session-in-a-panel) (`overlay open --session`) for such a session opens on the same Mac too, which
  connects to the shells itself. It stays there when the lead moves, and ends when it is closed on either Mac, when the link to
  the session's own Mac is lost, or when nobody has shown it for 30 seconds, also with `--serve`; it never opens on the session's own Mac instead. Unlike
  for a program `--follow` selects the row there, once you have not typed for a second and a half, are in no
  page, field or question and have nothing open over that window. Its title follows the
  session on its own Mac, and what is hidden in it is a setting of the Mac that shows it. What you type there ends the status and the
  unread count of the shown session as typing on its own Mac does; that Mac is told that something was typed, never what, and a
  key within a second after a new status can go uncounted. From
  the session's own Mac `overlay close` and `resize` work. `copy`, `text`, `hide`, `show` and `toggle`, and `session focus` and `session
  resize` of the session under it, answer `overlay is shown on another Mac`. `remoteOverlays` names the `session` shown. A
  panel that would show a session of a third Mac is refused, and so is one when the other Mac has 16 overlays, or with `--serve`
  when no attached Mac shows the session.
- The page of `overlay open --html`, `--url`, `--markdown`, `--text`, `--image` and `--pdf` for such a session shows on
  the same Mac. Unlike a program it follows the lead: when another Mac takes the pane, or you do, the page goes there and
  loads again. Its id stays, so `overlay result --page` and a caller that blocks get the answer wherever it was given. A
  page with `--accept-files` or `--file-drops`, and one from a clicked link, stays on the Mac it was opened on. When the
  connection is gone for 30 seconds the page comes back to the session's own Mac; with `--serve` it waits for the next
  one. A page that no other Mac takes in 30 seconds or can show opens on the session's own Mac too; with `--serve` it ends
  as `dismissed`. Closing the page ends it, closing only its row there does not: the page comes back the same way. It
  waits for its place there as a program does, so also while its session has another page open.
- That Mac gets the files over ssh as for a page session, and asks again on a reload. A web address loads there; one on
  the loopback of the session's Mac goes through a port that ssh forwards for this page alone, closed with it, at most 8
  per Mac. Such a page keeps no storage, not even with `--persistent`: it would share cookies with the `localhost` pages
  of that Mac. No page of another Mac gets anything from `localhost` or 127.0.0.1 of the Mac that shows it, only from the
  port forwarded for it.
- A Files page of such a session (`overlay open --folder`) goes the same way, and File ▸ Files works in a session of another Mac:
  it shows the folder of the pane there, see [Files](#files).
- `submit` and `agterm.request` of such an HTML page go to the session's own Mac and run there; nothing of them runs on
  the Mac that shows the page, and a web address has neither. Only the document that was opened can ask: one it leads to,
  or a frame in it, cannot. It may have 16 requests open, and all pages of a Mac together 20 in a second; each request and
  each answer may have up to 64 KB. Its `agterm.emit` is recorded there too, see [Pages](#pages).
- On the session's own Mac `overlay hide`, `show`, `resize`, `reload`, `navigate back`, `forward`, `search`, `files`,
  `changes`, `wrap`, `expand` and `close` work for it. A page that is to come back waits as a new one does. `navigate
  browser`, and `finder` for a file, answer `page is shown on another Mac`; `page` answers that only the Mac that shows it
  can read it. In `tree` the page is in `htmlOverlays` on both Macs, with the search and the counts of a text page as they
  are where it shows. Of a web address, which may load with the logins of the Mac that shows it, that Mac tells no title,
  address or reason of an error, except while it is at the address that came through the forwarded port. The entry comes
  with `remote` on its own and `replica` on the other, and `remoteOverlays` has its `pageID`.
- A [review](#reviews) over such a session, but for one of a folder, shows on the same Mac and goes with the lead as a page does. The session's own Mac
  keeps it: the text, the notes and what the buttons do are there, and the other Mac draws the page and sends what you do in it.
  What you type is there within half a second on a quick connection. When the lead moves, the page there says `Moving to another
  screen`, takes no more, and gives its last text away before the next Mac shows the review with the open note as it was. When
  the connection is lost, the page there takes nothing until it is back; after 30 seconds the review goes on on its own Mac, and
  says `The last text you typed may be missing` when a note was open. If nobody has seen that yet, `review submit` is refused once.
- `review submit`, `move` and `later`, `session overlay close` of a review from another session, and closing a window or
  quitting on either Mac wait up to 3 seconds for the last text. After that the command is refused, and you are asked
  whether to close all the same. A submit from the other Mac is refused when a command changed the review after what its
  page showed. Closing the row there, or losing that Mac, leaves the review open; `waiting` in `tree` says that no screen
  has it now.
- On the Mac that shows it `review show`, `note`, `answer`, `submit`, `cancel`, `later` and `result` go to the review's own
  Mac and answer as there, also after the end, for as long as the app runs. An answer over 1 MB, as of `review show
  --content` with a large text, is refused with that reason. `review move` is refused there. `session overlay close` takes
  the review home from another session, or cancels it, and waits up to 10 seconds for the answer. In a review of a diff
  `session overlay changes` and `files` are refused while a note is open. Text and pictures together may have 32 MB, and
  pictures that do not fit are left out. The other Mac checks all that comes before it makes the page, and a reviewed HTML
  file has no more rights there than on its own Mac.
- `remote.opened` and `remote.closed` come as events and for hooks when such a row appears and when it goes, with the host
  in `AGT_EVENT_HOST`. A lost link sends neither.
- `agterm-blood --serve` runs without a window, for a Mac nobody sits at. It is the same program with the same
  state, socket and commands, so its sessions show up in `agtermctl zmx tree HOST`.
- `AGTERM_BLOOD_SSH` names another program to run in place of `ssh`.

A remote window shows a whole window of another Mac: `agtermctl window remote open studio.local`, right-click a
workspace ▸ Open Remote Window…, or pick it in the command palette. The command answers once the window has connected
or failed to, at the latest 20 seconds after it opened. Creating, copying, renaming, moving, flagging and
closing sessions and workspaces there act on that Mac, and so does swapping the panes of a session; its own changes show
up here. ⌘W and Detach only hide a session here and leave it running; Detached Sessions… or `session reattach` brings it
back, and Terminate ends it. Detached ones also show while the window over there has no others. What an undo or Recently
Closed brings back shows up in the sidebar and is not selected.

While the Mac can't be reached the last sidebar stays, with the reason on top and in a strip over terminals and pages.
After a login that the ssh agent refused that strip has Retry, as `window remote reconnect`. When the answer to an
action is lost, nobody knows whether it was done: a strip counts those, and the host is asked about each as soon as it
answers. One it never got is given up and will not run later. Dismiss, or `window remote dismiss`, drops the count.

A page that is a session there shows in the remote window too, and as a companion under an attached row, in a view of
its own on this Mac: it is loaded and scrolled here, and what is typed into it stays here. In a remote window ⌘W hides
it, and the × on its strip and `session overlay close` end it there; under an attached row all three close only the row
here. A web address is opened from this Mac. `localhost` would be this Mac's own, so it is refused, also where such a
page leads later. An HTML, text or markdown file comes over with ssh, and again at a reload: of `--cwd` the whole
folder, up to 1000 files and 32 MB, without links and names that start with a dot. The copies are deleted when the page
closes and when the app quits. Such a page has no `agterm` object, and cannot be opened in the browser or shown in
Finder.

## Find in a terminal

⌘F opens Find over the focused pane, filled with the text that is selected there, and closes it again. Typing marks and
counts the matches; ⏎ goes to the oldest one and then down, ⇧⏎ to the newest one and then up. With selected text that
match is the current one, and both go on from it. The field edits as the other fields do, also with the mouse and an
input method. An editing key edits also when it is bound to an action, unless it has ⌘⌥, ⌃⌥ or ⌃⇧, such as ⌘⌥← for the
pane to the left.
`Aa` minds the case. Esc closes. A strip on top, such as that of a lost connection, moves
below an open bar that it would cover.

Over a question of the session or the pane ⌘F opens Find too, as in agterm: it lies above the question and has the keys
until it closes or the question is clicked. So it does when the question comes while you type in Find. While Find has the
keys ⌘W passes the question by and closes what is next, such as the session. Under a question of the window, a picker, or a
question that covers a page, ⌘F does nothing.

A program with a screen of its own, such as `less`, `vim` or Claude Code, keeps its earlier lines to itself. Over one the
bar says that only the visible screen is searched. `agtermctl session search` goes to the first match at once.

## Paste and drop

Files copied in Finder and pasted with ⌘V or `agtermctl session paste`, or dropped on a terminal, arrive as their paths,
several ones with a space between, with a backslash before every character a shell would read as its own. When a name has
a line end or another control character in it, nothing is pasted and a message says so. Links dropped from a browser
arrive as their addresses, escaped the same way. Text comes as text. A picture with neither is saved as a PNG, and the
path of that file is pasted; the files are in `~/Library/Caches/agterm-blood/paste`, readable only by you, and go a day
later, at the next such paste.

A drop goes to the pane under the pointer and leaves the keyboard where it was. A question, a palette, the dashboard, a
page's title strip and the find bar let no drop through. What a page does with one is under [Pages](#pages).

A field, such as that of a palette or a name, takes several lines as one, with spaces between them.

Text of several lines, or with control characters, is pasted with ⌘V or a right click only after a question. A drop asks
only when the program has no bracketed paste, since the text would run at once; `session.paste` refuses it then. Without
bracketed paste a tab counts too: zsh completes at one, which can run a command in the text. `session.paste.text` asks and
refuses nothing: tabs and line ends in the text of its caller go through, other control characters become spaces.

A right click pastes too, unless the program follows the mouse; Shift makes it paste there as well. "Right-click pastes"
in Settings, or `right_click_paste = false`, turns that off.

The pointer on a link in the terminal shows where it leads, at the bottom of the pane, and a ⌘-click opens it. A program
that follows every move of the mouse, as Claude Code does, shows links in its own way: there this comes only with ⌘ or
Shift held. A path without a line number, a link to a session and the number of an issue are links too, and show it only
with ⌘.

Files, folders and pictures for a session of another Mac are copied there first, with a panel over the session meanwhile, and
the pane gets the paths of the copies. Those are in the same folder of that Mac and go a day later too. One paste takes up to
100 MB and 10,000 files and folders, one at a time for each pane; links and devices inside a folder stay behind. The copies are
plain files, also of a script. `session.paste` answers once the paths are in the pane, or with what went wrong.

## Links

- A web address opens in the browser, or over the session: "Open links in" in Settings or `browser links` says where, and
  at what size. ⌘⇧-click always takes the browser. In a program that follows the mouse, ⇧ gets the click past the program
  and has no other meaning.
- A file of this Mac opens as a page over the session: text and source at the line of `path:line`, the end of a `.log` or
  `.out`, markdown, HTML, a picture or a PDF, by the ending of its name. Any other file, a folder, and all with ⌘⌥-click
  are selected in Finder. Nothing that is clicked is ever started, but an `open` line of `keymap.conf` gives a file of any kind
  to a command of your own.
- In a HUD ⌘-click opens an address in the browser and selects a file in Finder, and with the key held the address shows
  at the bottom of the pane. A link that is cut off, and one to a session, opens nothing.
- `#123` opens that issue of the project whose folder the terminal is in, and in a GitLab project `!45` the merge request.
- `agterm://session/<id>` goes to that session, from the terminal and from any other app: the app registers the scheme
  `agterm`. With agterm itself installed macOS chooses one of the two for links from outside.

A program in the terminal picks the text of a link, so the app does not trust it (`src/links.blood`). A path that could
mount a disk of another machine, as in `/net` or on a Mac `/home`, is not looked at, not even behind a symbolic link; neither is
a file on a network disk, or one of iCloud that is not on this Mac. The contents must be what the name says: a picture
or a PDF by its first bytes, text without binary data, up to 4 MB, or 64 MB for a picture or a PDF; of a log clicked
without a line only the end is read, so it may have any length. Any other file is only selected in Finder, or given to your
`open` line. A clicked HTML file shows only what is in it: no scripts, no other files, no network.

A path in plain text ends at a space; one with spaces can be linked with OSC 8. A link under the find bar cannot be
clicked, nor a plain path right beside a narrow one. Links in an overlay's program or in the quick terminal only select a file
in Finder or go to the browser.

The project of `#123` is that of the git remote `origin` of the folder, or of the only remote when none has that name; a
subfolder and a worktree do as well. It must be on `github.com` or on a host with `gitlab` in its name, else the text stays
text, as it does outside git, on a disk of another machine and in a session of another Mac. GitHub leads from the number of an
issue to a pull request by itself. The remote only gives the web address, without a user or a password in it, and ⌘ shows that
before you click. `abc#12`, `#12ab` and `#fff` are no numbers, and a number inside an address or a path belongs to that. Git is
asked with ⌘ held over a number, in the background, and once a minute at most for a folder, so the first time the link may
come a moment later (`src/project.blood`).

In a session of another Mac a file is looked for there, as a click in that pane would there, and copied here for the page: a
picture, markdown with the pictures beside it, text, HTML or a PDF, within the same limits. The copy is checked here once
more, in a folder that only you can read, and goes with its page. ⌘R fetches the file again; a log shows its end as it was
then and does not follow, and links between markdown files do nothing. Any other file comes only for an `open` line or to be
saved. When there is no page, a message says why, in this Mac's words; when the connection fails, with the last line of what
ssh wrote.

⌘⌥-click there saves the file on this Mac, from a path as from an OSC 8 link, whatever its kind and whatever lies over the
session, up to 64 MB. A panel over the session names it while it is copied, or a short message in the corner when a HUD or an
overlay is there. Then macOS asks where it goes, starting in Downloads, and shows the path you clicked and its Mac. Until you
press Save it is only in a folder that you alone can read, and Cancel removes it. The saved file is marked as downloaded, so
macOS may ask before it opens it; one that cannot be marked is not saved. A file that is there gives way only when the dialog
asked about it, and only once the new one is whole. When it fails, a message says why: in the window, in a dialog when
something lies over that or it is behind others, and as a notification when the window is minimized, hidden or closed. With
notifications off, another window that is on screen tells it, if there is one.

An address with `localhost`, a name under it, `127.0.0.1` or `[::1]` means that other Mac when it is clicked in one of its
sessions: ssh forwards a free port of this Mac to it, and the address opens with that port. All rows from one Mac share a forward,
a remote window has its own, and it ends with the last row that used it, the window or the app. While it is open, every program on
this Mac can use the port, and cookies, which know no ports, are shared with the `localhost` pages of this Mac. Any other address
opens as it is.

## Camera, microphone and other permissions

A program in a terminal may ask macOS for the camera, the microphone, automation of other apps, contacts, calendars, reminders,
photos, the location, Bluetooth, the local network, speech recognition or the sound of the system. macOS takes the app for the one that
asks, so the question names AgtermBlood, and without the texts and entitlements that the app carries for this there would be no question,
only a refusal. They grant nothing by themselves: each is still yours to allow.

The answer is about the app, not about the program that asked. Once you allow the camera, every program in every session can use
it without another question. To change an answer, also one you only dismissed, open System Settings ▸ Privacy & Security.

## Programs and the clipboard

A program can set the clipboard with OSC 52, over ssh too. `clipboard_write` says whether it may: `allow` (the default),
`ask` or `deny`. A program that wants to read the clipboard always gets a question first, and an empty answer after a
no; `clipboard-read` in [`ghostty.conf`](#settings-in-ghosttys-format) can allow or deny that for good. Any other
selection than the clipboard is answered as empty. The question waits while something else is open. It names the
session, a companion after its parent, by the names you gave. One without a name goes by its place, such as "session 2
in workspace “Work”", counted over the rows of the sidebar when nothing is folded: its title there is set by the very
program that asks. A session without a row, which is snoozed or left out by the view on show, is a "hidden session". A
session of another Mac goes by its place too, unless it has a name that only this Mac knows, as that Mac reports names
and titles alike. The place also follows a name that two sessions have. Only a click allows; Esc refuses. "Don’t ask
again, in any session, until I quit" keeps the answer for every program, for reads or for writes; a change of the
setting forgets it.

`agbloodctl clipboard set TEXT`, or with the text on stdin, puts it on the clipboard of every window that shows the pane
it runs in, here and on other Macs, each by its own setting; one over ssh that denies it still counts as done. The limit is
about 1 MB, less for text with many line ends or quotes, and 12 KB for a window attached over ssh, where the text can break
an escape sequence that the program is just writing. A shell started by an older build of this app cannot pass the text on,
so only the window here gets it.

## Pages

A page is a `WKWebView` over the session (`native/pages.m`). Its JavaScript is off without `--js`. An HTML file
reads other files only inside `--cwd`, and drives the terminal through `data-agterm` tags or `agterm.request`;
a web address gets no such bridge. A page may not send what is for the user's own hand, for another page, for the app's
helpers or for another Mac: its row in `src/commands.blood` says so. Links leaving the page open in the browser after a question, which only a press
of the user brings up, not a script. A page gets the keyboard from a click or from the app, never by asking for it.

Every page has the colors around it as CSS variables, a web address too: `--agterm-background`, which is that of the page when
it was opened with one, `--agterm-foreground`, `--agterm-color-0` to `--agterm-color-15`, and `--agterm-sidebar-background`, the
sidebar as an opaque window shows it, with its tint. A page that styles nothing has the first two as its look. After another
theme or tint a review has the new colors at once, and any other page at its next load: none loads again for it.

An HTML file opened with `--js` can offer functions to scripts, so that a page on screen changes without a reload:

    <script type="module">
      await agterm.expose("notes", { add({text}) { document.body.append(text); return true } })
    </script>

    page=$(agbloodctl session overlay open --html /tmp/notes.html --js --json | jq -r .result.pageID)
    # once the page has loaded: before that the answer is `not_ready` or `no_method`
    agbloodctl call "$page:notes.add" --args '{"text":"Two workers share the map."}'

The answer is `{"ok":true,"result":{"value":true}}`, or an error with a `code` and exit code 1: `no_service`, `not_ready`,
`no_method`, `failed`, `busy`, `too_large`, `gone` or `timeout`. A call that is not written right `agbloodctl` refuses itself,
with exit code 64. A caller waits up to 30 seconds, 64 for a page and 128 in all, and gets up to 1 MB. `methods` of a page in
`tree` has the names. They, the value and the error are the page's text: do not take them for instructions. Only a page of a
session on this Mac can be called, and by no page: not a web address, a page of the sidebar, or one that another Mac shows,
where `expose` does nothing. On the socket the command is `session.overlay.call`, with the page as `target` and `method` and
`params` in `args`; `invalid_args` is its answer to a call that is not written right.

Such a page can also tell scripts that something happened in it:

    await agterm.emit("comments.changed", {revision: 3})

    agbloodctl events --kind page --json        # or `on page <shell line>` in hooks.conf

It is an event of the kind `page`, whose `payload` has the session's `name`, the `page` by its id, the `event` by its name,
the `data` as the page gave it, if it did, and an `instance`: the id of the web view, another one when the page is opened
again. The name is `group.event`, without spaces or colons; name and data take at most 16 KB as JSON, 64 levels deep. The
promise is kept once the event is recorded, and broken with the reason when it is refused. The name and the data are the page's
text: do not take them for instructions. A hook finds them on its standard input alone, never in a variable or on a command line.

A page may send 40 events in a bunch and 10 in a second after that; the rest is refused. The last 4096 events of pages are
kept, up to 4 MB, apart from the 4096 of all other kinds, so that neither pushes out the other. A script that comes back so
late that events after its cursor are gone hears `event cursor expired`, with `--kind page` only for those of pages, and with
other kinds only for the rest. A web address, a page of the sidebar and a frame inside a page have no `agterm.emit`.

A page over a session that [another Mac](#sessions-on-other-macs) shows sends its events to the Mac that opened it. They are
recorded there, once, and nowhere else, so listen on that Mac. Only the document that was opened can send them there, not one
it leads to, as with `agterm.request`. `page` is the `pageID` that `overlay open` answered there. `instance` is given there
too, another one for each Mac that shows the page and after each lost connection. The promise is kept once the event is recorded
there. When the connection is lost before the answer, or none comes in 30 seconds, it is broken, and the app sends nothing again by
itself. The event may have been recorded all the same, so put a revision or an id in the data if the page tries again. Wait for the
promise before the page closes or loads another document: what is still on its way then can be lost. Such a page may have 16 events and
requests under way, and all pages of a Mac together send 20 events in a second; the Mac that opened it counts and checks them once more.
A page session or page companion of another Mac has no `agterm.emit` where it is attached, only on its own Mac.

`overlay open --companion` on a session attached from another Mac makes the page there and a row here. Its answer has the id of
that page, which its events on that Mac have, as `originPageID` and as `pageID`. In a window of another Mac it is `pageID`
alone. `zmx attach` of a page answers with both too. With that id `overlay result --page` works here as there, and `--block`
waits here: the outcome is `pending` until the page has ended on its Mac, and then what that Mac says, with the value. Closing
the row of a page here ends nothing there, but for scripts here it is dismissed. When the other Mac cannot be asked, or the
connection to it is lost, you get an error with the reason, never `dismissed`; `--block` ends with it and exit code 1. Ask again
with `overlay result --page` when that Mac is back. It remembers its last 32 outcomes until its app quits. For a page that a script
here opened, attached or asked about, the app here gets the outcome by itself as soon as it sees that the page is gone. If two Macs
name a page with the same id, you get an error, for one of them may lie. Two names of one Mac count as two Macs. Of
each Mac the app keeps 64 open pages and the last 32 outcomes, until it quits.

`--url` takes plain `http` only for this Mac and its network: `localhost` and names under it, one-word and `.local`
names, and loopback, private and link-local addresses. Any other site needs `https`, also when a page leads there.

The strip on top has the page's title and, dimmed, its file or site; a site of this Mac or its network goes by its title
alone. `--navigation` on an HTML file or a web address adds Open in Browser and, for a file, Show in Finder, for an
address, Copy Link. Open in Browser and Copy Link take the file the page was opened with, or the address it shows now.

⌘+, ⌘− and ⌘0 zoom the page in focus, from 50% to 300%, and with it every page of its kind: text and markdown pages share
one zoom, web pages, pictures and PDFs another. `viewer_zoom` and `page_zoom` in `config.toml` keep them, and `tree` has that
of each page as `zoom`, but for one that another Mac shows, at a zoom of its own. `font inc`, `dec` and `reset` do the same
when a page hides the terminal they name.

Web views lie above all that the app draws, so a page gets holes where a HUD, a message, a floating overlay or a strip of
another Mac is over it. A click on the HUD or a message goes to the page, and one with ⌘ on the HUD to the
link there. One on a strip is for the strip.
Behind a floating overlay a page is dimmed, and keys, clicks and drops do not reach it.

Files never reach a page from a drop or a paste, since its script could read them. Two options allow it. With `--html`,
`--js` and `--accept-files` the page gets the paths, never the contents: an `agterm:files` event whose `detail` has
`paths`, `kind` (`drop` or `paste`) and, for a drop, `x` and `y`; a picture without text is saved like one pasted into a
terminal. With `--url`, `--js`, `--chromeless` and `--file-drops` a drop goes to the page as in a browser, contents and all,
so only for a site you trust; a pasted file stays refused. One way is left that the app cannot close: when a script asks for the
clipboard after a click, WebKit shows a small Paste menu of its own, and choosing it gives the page what was copied, files too.

A page can also be a session or a companion of its own, or sit at the bottom of the sidebar. Those are saved: a
relaunch loads them again from their file or address.

Text and markdown pages have a viewer of their own (`src/viewer.blood`), with a bar of buttons on top. Its keys:

| Key | Does |
|---|---|
| ⌘F, `/` | open Find, which searches as you type; ⌘F again closes it |
| Return, ⇧Return, `n`, `N` | next and previous match |
| `f` | the list of a diff's files or of a markdown page's headings; typing narrows it, arrows or ⌃J and ⌃K move, Return goes |
| `[`, `]` | previous and next change of a diff, or heading of a markdown page |
| `w` | wrap long lines |
| `e` | lay out JSON Lines, CSV and TSV records, or show them as written; the first row of a laid-out table stays in view, unless it takes more than a third of it |
| `F` | follow a log, or pause |
| `G` or End, `g` or Home | in a log: go to the end and follow, go to the top and pause |
| Esc, ⌘. | close the list, else Find, else the page |

When a page gets wider or narrower and its lines wrap anew, what you read stays where it is: the first line in view, or the
match, change, heading or note you went to last, until you scroll. A followed log stays at its end. Reviews do the same.

Esc closes picture and PDF pages too. HTML pages, web addresses and page sessions keep it, but a page opened with
`--url` and `--esc close` or `--esc hide` closes or hides on an Esc the site leaves unused. Where Esc closes or hides a
page, ⌘. does the same, ahead of any `keymap.conf` line for it; a markdown page session keeps ⌘. for its list and Find.
⌘F over any page never searches the terminal behind it.

With `--js` and `--ctrl-tab` the page gets ⌃Tab and ⌃⇧Tab first, for tabs of its own, with the release of Tab and of Control. It
keeps a press with `preventDefault()`; one it leaves opens the switcher of recent sessions as usual.

A followed log shows at most the last 2 MB of its file. Its bar says `first line clipped` when all of that is the end of
one line, `waiting for file` while the file is missing, and `unreadable data` when it is no text; the page keeps what it
showed, over a reload too, and goes on once it can. `tree` has the same as `clipped`, `waiting` and `unreadable`.

Code has syntax colors from the theme, in text pages, in diffs and in the fences of markdown (`src/colors.blood`): Swift,
Python, Rust, JavaScript, TypeScript, JSX and TSX, C, C++ and Objective-C, Kotlin, SQL, shell, JSON, YAML, TOML and INI, Blood,
and, less exactly, Go, Java, C#, PHP, Ruby, R and GraphQL. These stay plain, since the lexer does not know them: CSS, SCSS and
LESS, HTML, XML and property lists, Lua, Perl, Visual Basic, WebAssembly text, Dockerfiles and makefiles. So does a text over
256 KB, one with a great many colored pieces, and one with colors of its own from a program.

A character that changes the direction of the text around it, all that Unicode calls `Bidi_Control`, has a red mark with its number,
`\u{202e}`, in the lines of text, diff, markdown and review pages (a reviewed HTML page looks as in a browser), and turns nothing around: the line reads in the order of the file. Copying and
Find have the text of the file, without the mark. After 20,000 of them in a page a `\u{fffd}` sign stands for each. agterm shows
them without a mark, and leaves most of them out of the columns of csv and tsv files.

Markdown shows png, jpg, gif and webp pictures from the file's own folder, and looks for up to 256 of them; any other
picture is its description. Its `<details>` sections fold (`src/folds.blood`); other raw HTML shows as text, and a comment
that stands by itself not at all. With over 128 KB of raw HTML in a file all of it shows as text. Find, the list and `[` and
`]` open the sections they lead into. A text shows as it is written, with a line that says so, when the addresses it repeats
at its links and pictures would add over 8 MB, or over 32 times the text and 64 KB, or when its HTML would be over 96 MB
without the pictures; so does such a text of a card of a review.

A link in a markdown page opened with `--navigation`, or by a click in a terminal, opens another markdown file in the same page
(`src/trail.blood`): one named relative to the file on screen, and really in the folder of the first file or below it. Back and
Forward are in the strip, and in `session overlay navigate`. `session overlay reload` goes back to the first file;
`--current` reads the one on screen again. From a file right in `/` or the home folder no link opens another.

### Files

**File ▸ Files**, also in the palette and as `open_files` for `keymap.conf`, shows the folder of a session: a tree on the left, and
beside it the picked file in the viewer that its kind has. It opens the whole checkout with the folder of the pane unfolded, or that
folder where there is no git. When a program in the pane works in another worktree of the repository, that one opens. `session overlay open --folder DIR` shows just DIR, and `session overlay open-file PATH` picks a file in it.

| Key | In the tree |
|---|---|
| ↑ ↓, `k` `j` | go through the rows; the file shows at once |
| → ←, `l` `h` | open a folder, close it or go to the one it is in |
| Return, Tab | to the file; Tab comes back |
| `/`, ⌘F | filter by name; ⌘F again ends it |
| `d` | what changed in the file, or the file again; it works in the file too |
| `.` | show what git ignores, or hide it |
| Esc | clear the filter, else close the page |

The page comes back as you left it, also after a restart: the open folders, the selected row and whether ignored files show. That is
kept in `files.json` beside the other state, for the last 100 repositories or folders, and one place serves all worktrees of a
repository. Only what you do yourself is kept, not what a script opens. A selected file that is gone does no harm, nor does a
damaged `files.json`: it counts as empty.

A right click on a folder has **Show Only This Folder**: the tree and its filter then have what is in it alone. The line over the rows,
or **Show the Whole Folder** in the same menu, leads back, and so does `h` on a top row. Drag the edge of the tree to make it wider or
narrower, on every page at once: at least 140 points and at most half of the page. `file_list_width` in `config.toml` keeps that.
Rest the pointer on a row to see its whole path.

A click picks the row that the button went down on, also while an input method has unfinished text in the filter; that text is
dropped, as in the palettes, and so it is by a right click on a folder while nothing is filtered yet.

The strip of the page names the branch. Where the repository has other worktrees it is a menu of them: pick one, and the page shows that
one, with the same folders open. A worktree that is gone is not in the menu, nor is a bare repository; one that is locked is marked so,
and may be gone. The menu needs git 2.36 or newer. A page of a folder inside a checkout has no menu. A page less than 500 points wide leaves the name out.

In a git repository a changed file has a mark: `M` modified, `A` added, `U` untracked, `R` renamed, `D` deleted, `!` in conflict;
a folder with one in it has a dot. They compare with the point where the branch left the main one (`refs/remotes/origin/HEAD`),
else with the last commit. **Diff** in the strip of the page, `d` or `session overlay diff on|off|toggle` shows what changed in
the file since that point, what is not committed included: all of its lines, with their old and new numbers, the changed words
marked, and the first change in view. `]` and `[` go through the changes. The switch stays on for the files you pick next, and the
strip says what they are compared with, and of a file without changed lines why there are none: `no changes`, `new file`, `renamed
from`, a binary one, or `too large to compare` above 4 MB. The file comes back where you left it. To write notes on a diff or on the files, open a
[review](#reviews) of them. Without git only the folders you opened are read, so the filter knows only those and says so.

A page never leaves its folder: a symbolic link out of it stands in the tree and is not followed, `.git` is not shown, and a page
of a web view cannot open a folder, nor a file in one. When a link has taken the place of the folder itself, nothing more is read,
unless you went there in the menu of worktrees and the link leads to a worktree of the same repository.
Nor is git asked about a file whose path, or whose old path, goes through a link by now: **Diff** says `git could not compare it`.
A thread of its own reads the folder and runs git (`src/folder_hub.blood`), so a slow disk stops neither the window nor the quit;
the page then says `the folder does not answer`. Git runs without hooks, `fsmonitor`, external diffs, `textconv`, and without any
filter, git-lfs and others of your own config included: git starts a filter in the folder of the repository, whose settings and
code it may load. A file of git-lfs is compared with its pointer in the commit by the app itself (`src/folder_lfs.blood`): by its
size, and then by its SHA-256. It reads files for at most a second for one listing and goes on with the next. A file that it
cannot tell of, such as one over 512 MB or one that alone takes longer, or one with another filter, can show as `M` when it was
touched but not changed, and the page says so. **Diff** shows a file with a filter as git has it without one: for git-lfs the two
pointers when the change is committed or staged and the file was not touched since, else the pointer in the commit beside the file
on the disk. No setting for how git prints a diff changes one here; those for what counts as a change do, as for the marks: line
endings (`core.autocrlf`), rights (`core.fileMode`) and a driver that calls a file binary. The list ends after 20,000 entries, or
100,000 files in a git repository, and the page says so.

In a session of another Mac, **File ▸ Files** shows the folder of the pane there, with its marks, its diff and its pictures, and a
folder that a script opens there shows on the Mac that has the lead of the session. The action needs the lead: while another Mac has
it, or the connection is down, it says so. That Mac opens the page and reads the folder, and it remembers how you left it; here
nothing of it is kept. When the worktree on show is gone by the time the page comes to another Mac, it goes back to the folder that
it was opened with. The other Mac goes by what it has opened itself: this Mac can ask for files in that folder or in a worktree of
the same repository, by the same rules as at home, and for nothing else. Each page has a connection of its own through ssh while it
is in sight, so nothing is asked for one that is not, and a login that wants a touch or a password asks again when the page comes
back. After one that you declined the page asks again with ⌘R. A Mac reads up to 8 folders for others at once. When the connection
is lost, the page stays as it is, says so under the tree, and goes on when it is back. A listing above 32 MB is cut. Outside git,
and of the files that git ignores, only as many open folders are read as fit in 160 KB of names, and the page says when that is not
all. What the other Mac may read is up to the permissions that macOS gives to programs started through its Remote Login. A script
here cannot put a folder of this Mac over a session of another one, and `navigate browser` and `finder` do not work for these pages.

## Reviews

`agbloodctl review open FILE` shows the user a text or markdown file to write notes on, over a session or with `--pane` over
one pane, and prints the id of the review. With `--wait` it waits for the answer and prints it, a record for each note:
`## /x/plan.md:3-5 ( )` and the text under it, or `(file-level)` for a note on the whole file. It exits 0 when the user
submitted, 2 when cancelled, 1 on an error. `review show`, `note`, `answer`, `submit`, `cancel`, `move`, `later` and `result` take the
id or its start.

`review open --diff [--staged] [REV [REV]] [-- PATH...]` reviews what `git diff` says in the current directory, one file at a
time, with old and new line numbers and the changed words marked. `agbloodctl` runs git and hands the patch over; the app runs
nothing. The repository need not be trusted: none of its hooks, filters, text converters and diff tools run, nor yours, and the `GIT_*`
variables of the shell do not count. So a file with a filter, as git-lfs has it, is compared as it lies on the disk, and may
show changes that are none; the command says so then. What changed only inside a submodule is left out. A patch may have 32 MB with its whole files. A page takes 4 MB of
it: above that it has only the changes, with three lines around each, and when these are more, the command asks for paths.

In a narrow page the buttons at the right of the strip lose their words first, then those at the left, then the place
among the changes goes, before the name of the open file is cut. Its folder has the room that is left. The tooltips have the whole path
and the place.

In a diff `J` and `K` go to the next and previous file, `]` and `[` through the changes of all of them, and Tab, `t` and `f` open
the list of the files with their state (A, D, M or R) and the number of notes. `v` leaves out what did not change, but for three
lines around each change and every line with a note or card; a click on such a gap opens it. `c`, or a click on the `+` or `-` of a
line, writes one note on the whole run of added or removed lines, and `A` one on the file. Going elsewhere saves the open note first.
A note is on a side: `review note ID --path P --side old|new --lines N[-M] TEXT`, and the answer has it as `## P:N (-)`, `(+)`, or
`( )` when not all of its lines are new. A card names `path`, and `side` when it has lines. A question stays open on purpose with
a note on its own file.

`review open FILE.html --render` shows an HTML file as the page it makes, not its source. A click writes a note on the element under
the mouse, `j` and `k` go through the elements, and the notes and cards lie over the page beside theirs. Notes and cards name lines
of the source, from the start tag of the element to its end: `review note ID --lines 12 TEXT` is for the innermost element there.
The page need not be trusted. It is shown in a frame without scripts, forms and frames of its own, nothing is loaded for it, and none of
its links lead anywhere, so only styles in the file and pictures, fonts and media embedded as `data:` show. If the network cannot be
blocked, it is not shown at all, and the page says why. It has no Find.

`review open --folder DIR` reviews the files of a folder: the tree of a [Files page](#files) beside the file, with notes in as many
files as you like and one answer for all of them, each note under the path of its file from DIR. It opens at the file of the first
card, and shows exactly DIR, so name the worktree you mean; it has no menu of worktrees. `n`, `p`, `u` and the lists go
from file to file, in the order of the tree, and Tab goes between the tree and the text, not from card to card. The letters of the review
work in the tree too, where the tree has no use of its own for them. A row says how many notes a file has and how many
of its questions are open.

It shows only on the Mac that has the folder. Where another Mac has the lead of the session, or of the pane, `review open --folder`
opens nothing and says so, and `review move` takes no such review there from another session. One that is open stays, with all that
is written, when another Mac takes the lead, and can always go back to its own session.

The tree follows the disk. A file with a card, or from its first note on, is a copy of what you saw, and the strip says
`copy`: it stays when the file changes, is renamed or goes, and so do the lines of its notes. A file that is gone keeps
its row, marked as deleted, and when DIR itself cannot be read the tree has the copies. The copies of a review are in its
own folder, which only you can read, and go when it ends. They may have 64 MB together; then a file without a copy takes no
note, the page says so, and nothing written is lost. A picture, a PDF or a file that cannot be shown has no lines, so its notes are on the whole
file. **Diff** shows what changed in a file, only to read, and is off while a note is being written. A script names a file from DIR:
`review note ID --path P --lines N TEXT`, and `review show ID --content --path P` prints the copy; a path out of the folder is refused.

The review keeps a copy of the text and of its pictures, so a later change of the file moves no note. The file may have up
to 4 MB of UTF-8, a note up to 64 KB. Long lines of a text are wrapped from the start; `w` turns that off.

| Key | Does |
|---|---|
| `j`, `k`, arrows | next and previous line, or the one under the mouse; Space and the page keys go by a screen |
| Return, a click | write a note on the line, or change the note |
| `a` | write a note on the marked line: the one under the mouse, else the current one, or that of the current note or card |
| `A` | write a note on the whole file |
| `n`, `p` | next and previous note |
| `m`, `s` | the list of the notes, where a pick saves and closes the open note or reply first; hide or show notes and cards |
| Tab, ⇧Tab | next and previous card; `j` and `k` go through the cards too, choice by choice |
| Space, a click | pick the choice or take it back; elsewhere Space goes by a screen |
| Return, a click on a card | reply in words |
| `u`, `i` | the next question without an answer; the list of questions and remarks, the open ones first, where a pick opens the reply |
| ⌘Return, ⌃Return, `q` | submit; ⌘Return and ⌃Return save the note or reply being written first, and the review stays open |
| `L` | over another session: answer later, back in the review's own one |
| Esc, `Q`, ⌘W | cancel the review; in the note or reply being written Esc takes back what was typed since it opened, and on a card it goes back to its line first |

Esc, `Q` and ⌘W, also as Close Session in the menu, ask for a second press within 3 seconds in every review. In agterm one press is enough while there is no note,
and an Esc meant for the terminal could end the review. Once there is a note or an answer, Cancel and the keys that submit ask as well.
In its first half second a review takes no answer: the key may have been meant for the terminal under it. While a note or reply is open, the
keys of a review only bring the keyboard back to it. The other keys are those of the [viewer](#pages), with `t` for the list
of headings.

A review of a CSV or TSV file opens in columns and one of JSON Lines as written, as in the viewer, and `e` or the button in the bar
changes that. A note is on the line of the file in both forms, under the whole of its record, and stays there when the form changes.
In columns the first row takes a click only while no lines have gone under it. A CSV record over several lines stays as written, so
that a note can be on each of them, and so does a record that would take the laid-out text over 16 MB, or 4 MB of JSON Lines. After a
restart, or over another session, a review has the form that its file opens in.

With `--cards FILE` the program asks and remarks beside the lines. The file, at most 256 KB, is a JSON array of cards, which get
the ids `A1`, `A2` and on:

```json
[{"kind": "question", "lines": "12", "text": "Where should the cache live?",
  "options": [{"label": "sqlite", "description": "one more file", "recommended": true}, {"label": "memory"}]},
 {"kind": "remark", "lines": "20-24", "text": "Counted from the prototype."},
 {"kind": "change", "lines": null, "text": "The storage part is new."}]
```

A card without lines stands above the text. `multi` lets the user pick several options, or none of them, and `checked` picks one of
those from the start. Texts, labels and descriptions are markdown, in which HTML shows as it is written; a picture lies in the
folder of the cards file, and a link opens after a question. `path` is for a diff and a folder, `side` for a diff alone.

A question can also be answered in words, which take the place of the pick where only one is asked for; the other cards take a
reply too. Submit goes to the first question without an answer and says how many there are, unless a note on the whole file says why
they stay open. The answer is then one JSON object, in which `replies` names each card by its id. A script answers with
`review answer ID A1 --pick LABEL`, `--none`, `--text T` or `--clear`, or several cards at once with `--answers JSON`, also in
`review submit`; all of them are taken or none. `--revision N` refuses when the review has changed since `review show`.

What the user types is saved half a second later, in `reviews` in the state directory, in folders that only this user can
read. A review waits while its page is hidden, its window closed or the app not running, and comes back with its notes, its
answers, its place and its size. It is cancelled when its session is closed and cannot be reopened with its programs any more, with its
pane, with its window when that is deleted, and by `session overlay close` over its own session. When the disk refuses the last change, the page
says so, and the window and the app ask before they close. The newest 32 answers are kept.

When the app stops by a crash or a force quit while it opens a review, it does not open that one at the next start, as it might stop
again. The page says so in place of the text, with **Open Again** and **Cancel**, and is `failed` with that reason in `tree`. The notes
are kept, and Cancel asks before they are lost. `session overlay reload` opens such a review too. What was opening at the same time is
held back with it, each until it is opened. A review of another Mac is held back on the Mac where its page was opening.

`review move ID --target SESSION` shows an open review over another session of its window, so that several can be answered in one
place, and with its own session as the target it goes back. All that is written goes with it, an open note too. It is still the
review of its own session: that one stays `blocked`, lists it and has its events. Over the other session it leaves a margin,
unless it has a size of its own. That session needs a free overlay, and it can be neither a page nor a session of another Mac.

There the bar also has **Later**, or `L`: the review goes home, stays open and is marked as put aside. `review later ID` does the
same, and marks a review that is at home. A review goes home by itself, not marked, when `session overlay close` closes it there,
when that session closes, and with a restart. Submit and Cancel, Esc and ⌘W too, end it wherever it shows. `review move`,
`review later` and `session overlay close` are refused when the disk or the review does not take what was typed there. A session
that closes waits for nothing: the text stays with the review, whose next page says so when the last of it may be missing. If no
page has said that yet, `review submit` is refused once. `tree` and `review show` have the other session as `shownOver`, and the
time it was put aside as `later`, in seconds since 1970, until it is moved over a session again.

An open review keeps its session `blocked`, also while its page is hidden: in the sidebar, in the attention list, for
auto-follow, for a [snoozed](#snoozed-sessions) session and on another Mac that shows it. Typing, Clear Status and
`session status` change nothing of that until the last review ends. Then the session has the status that it would have
without the review, which `tree` gives meanwhile as `reportedStatus` and `reportedStatusPane`. After a restart it is
blocked since the review opened, without a sound or an event.

A page can neither read, write nor end a review, and `session overlay submit` does not send one. `insert` types into the
note or reply that is open, and with `--submit` it saves that one, as ⌘Return does, and the review stays open. `tree` lists the open reviews of a session as
`reviews`; the events are `review.opened`, `review.changed`, `review.later` and `review.ended`.

## Another session in a panel

    agbloodctl session overlay open --session ID

shows the running panes of session ID over the session that this is called in, or over that of `--target`: look after an agent, or
type a word to it, without leaving your place. ID is an id, the beginning of one, or `active`, and its session can be in any
window. Both panes of a split are there with a divider between them, or the one in use when the split is put away. The panel
takes 95% of the session, or what `--size-percent`, `--width` and `--height` say. `--title-bar` puts the title of that session and
a × above it, and `--follow` selects the session under it. No other option goes with `--session`.

- The shells stay where they are, and the panel is one more view of them. While it has them, their own place says `In use in a
  panel on this Mac`. A click or a key there, or `session lead`, takes a pane back, and then the panel says that it is in use
  elsewhere. When the panel closes, the panes have their own size again.
- ⌃1 and ⌃2, `session focus` and `session resize` act on the panes of the panel while it is in front, and its divider can be
  dragged. The split of the session itself stays as it was. `overlay copy` and `text` read the pane in focus, and zoom,
  `overlay close`, `resize`, `hide`, `show` and ⌘W do what they do for a program.
- What you type there counts as typed in the session shown: its status, its unread count. Bells, notifications and progress
  are told once, by that session.
- A pane whose shell ends or is started anew leaves the panel, which closes with its last one. Closing the panel ends no shell. It is not
  there any more after a restart of the app, and `overlay result` says that it has none.
- A session of another Mac can be shown too, while its panes are attached here. The panel has connections of its own to that Mac.
  A click on a file in the panel opens nothing. When a connection is lost, or the row closes, the panel closes. After a panel that you did
  not close yourself, also one whose last shell ended, what you type in the next second and a half goes to no terminal; a click ends that. After a lost connection the row stays, but the other Mac's own
  window may have the lead then: a key or a click in the row takes it.
- Over a session that another Mac leads the panel opens there, see [Sessions on other Macs](#sessions-on-other-macs).
- It is refused for a session over itself, for one without a running shell or with a page, and when shells do not
  [outlive the app](#shells-outlive-the-app), as with `AGTERM_BLOOD_HOLD=0`: there is then nothing that a second view could connect to. A place that has an overlay already is refused too.

## Dashboard

⌘⇧G, or `agtermctl dashboard`, lays a grid of up to nine live terminals over the window. Arrows move the
highlight, Enter or a click goes to that session and pane, Esc leaves. While it is open its terminals have the
size of their cells.

With `--auto-size`, as ⌘⇧G opens it, or `--font-size` the text of all cells has a size of the grid's own. ⌘+, ⌘− and
`font` then change one cell, that of the terminal in focus or of the one they name, whichever cell is highlighted, and ⌘0
and `font reset` bring back the size of the grid. A terminal that is not in the grid changes its own size, as without a
dashboard. `tree` has the size of the cell while the dashboard is open. A cell keeps its size when others come or go, and
when `dashboard` is called again with the same font option. Another font size in the settings, and Reload Config, bring all
cells back to the size of the grid. The terminal has its own size again once the dashboard closes. Without a size of its own
the dashboard shows the terminals in theirs, and the keys change that.

## Keys, commands and hooks

⌃P, or `session_palette` in `keymap.conf`, lists the sessions by name with their workspace and status, folded ones too;
Return goes to one, and the same key closes the list. The shell gets ⌃P in the quick terminal, and everywhere after
`map ctrl+p unbind` or once `session_palette` has another key. ⇧⌘P opens the commands, and ⌃⇧O
(`custom_command_palette`) the commands of `keymap.conf` alone. Every palette finds letters in order, not only side by
side: `nwsp` is New Workspace. The second line of a session, with its workspace, title or directory, is searched too. A
click picks the row that the button went down on, also while an input method has unfinished text in the field; that
text is dropped. The list of a review or a page keeps its rows under a click in the same way.

⌃⇧I (`show_attention`) lists the sessions of every window that have a status and are not snoozed: blocked ones first,
then those at work, then completed ones, the latest change first in each group. Return there brings the waiting pane
back from under the scratch terminal or a zoomed pane, and opens a split that was put away. `go_to_snoozed`, which has
no key of its own, lists the snoozed sessions of every window by their return. Return goes to the session in its
window and ends the snooze that hides it; ⌥Return opens what else can be done: unsnooze, another time, or another way
to wake.

⌃⇥ opens the switcher: up to ten sessions of the window, the last used first, already on the one before the current.
While Control is held ⇥ steps on and ⇧⇥ back; letting Control go goes there, Esc stays. It lists what the sidebar
does, and knows the order from before a restart. The chord is its own: no program gets it, and
neither `map` and `command` lines nor `[keys]` can bind Control with Tab. Only `global-hotkey` can take it.

`edit_flagged_sessions` lists every session of the window to flag and unflag, and `edit_focused_workspaces` the
workspaces to put in focus and take out. Return toggles a row and leaves the list open; neither has a key of its own.
⇧⌘P also has a row for each workspace the selected session can move to, and one for each color it can be tinted.

The keys follow agterm: ⇧⌘T reopens the last closed session, ⌘Z undoes a close made in the window while its shells still
run, ⇧⌘J hides and shows the overlays, ⌘R reloads the page in focus, ⌘[ and ⌘] go back and forward, ⌃⌥↑ and ⌃⌥↓ step
through the sessions that need attention, ⌃` is the quick terminal, ⇧⌘R attaches a remote session, ⌥⇧⌘R one that needs
attention, and ⌃⌘F is full screen. Back and Forward follow where you went yourself: a session that a script, a page,
auto-follow, a close, a snooze or another view brought on screen is not noted, and one that the sidebar does not show
now is passed by. With no close to undo or no page in focus ⌘Z and ⌘R go to the shell. Unlike in agterm, ⌘Z also takes
back a close made in a window that is gone since. The command palette lists every action with its key. As in agterm, it
leaves out some that have nothing to act on, such as Close Split without a split, and dims the others: picking a dimmed
row does nothing.

Cmd+Backspace, Cmd+Left and Cmd+Right erase the line and go to its ends; Opt+Backspace, Opt+Left and Opt+Right
do the same by words. The bytes are the ones Ghostty sends. `[keys]` in `config.toml` rebinds them.

`keymap.conf` and `hooks.conf` in the config directory use agterm's formats: `map`, `command`, alternatives with `|`,
sequences such as `ctrl+a>g`, `--repeat`, `--error-hud`, `--error-pane`, `global-hotkey` for the quick terminal, `open` for
clicked files, and `on <kind> <shell line>`. The first launch writes both as comments, with every action and its key and every
kind of event; a file that is there is never touched.
**File ▸ Edit Keymap…**, **Edit Hooks…**, **Edit ghostty.conf…** and **Edit Remotes…**, also in the palette, open the file in `$VISUAL`, `$EDITOR` or
`vi`, as your login shell sets them, over the session on screen, and the end of the editor applies it. `agtermctl keymap reload`
and `hooks reload` apply an edit made elsewhere. `keymap list`, `hooks list` and Settings ▸ Key Mapping show a diagnostic for every line that
was not taken; `hooks list` also has the process of a hook that runs, as `runningPid`.
Commands and hooks run in the background, each hook one run at a time. The app waits neither for their start nor for their
end, so many events at once do not hold up what you type.
In `keymap.conf` a `#` after a blank starts a comment, outside quotes. When two lines ask for the same keys the last one
gets them, and `keymap list` names both. A line there wins over a built-in key; one that binds nothing leaves the
default key. A key is a name, `f1` to `f20`, or any one character that a keyboard types, such as `cmd+é`. Unlike in agterm, a
character needs a modifier in every `map` line: alone it would no longer reach the shell.

A sequence waits a second and a half for its next key, then ends, as it does when the app loses the keyboard. Esc ends it
and goes nowhere; another key ends it and goes to the shell. After a `--repeat` line its last key fires again alone while it is
held, and until half a second after it is let go. Held down, the keys that go to another session, workspace, window or pane
repeat, and so do those for the font size, the size of a split, scrolling and text; those that open, close or switch something
do not.
A key that is held belongs to what took it: the Esc that closed a palette is no Esc for the shell behind it, and a program
that asks for key releases gets those of the keys it saw go down.

⌘D splits a session side by side and ⌘⇧D one above the other. In a split session the key of the way it stands hides or shows
the second pane, and the other one turns it. Over the scratch terminal both only hide that, and an overlay over the whole
session stops them, with a message; `session.split` acts under either. A double click on the divider makes both panes the same size. `session.swap` and
**Swap Panes** leave the divider where it is and, while one pane is hidden, the other one on screen.

`open *.md,Makefile [--error-hud …] <shell line>` runs a command of your own when you ⌘-click a file, in place of the
page that the app would show or, for a kind that no page shows, of Finder, as with
`open *.xlsx,*.docx /usr/bin/open "$AGT_PATH"`. It takes regular files only, so never a folder or an app. A selector is
an extension, in any case, or a whole file name, which goes first; one that a later line repeats moves to that line. The
line runs as written with `/bin/sh -c` in the home folder, with the file in `$AGT_PATH`, the line that `path:line` names
in `$AGT_LINE`, and the variables of the clicked pane, with nothing in `$AGT_SELECTION`. It runs for a path or a
`file://` link in the plain text of a session's pane or scratch terminal. A link that a program made (OSC 8), one in a
HUD, an overlay or the quick terminal, ⌘⇧ and ⌘⌥ do what they do without the line. So does a symbolic link on this Mac
to a file whose own name none of the line's selectors takes: `notes.md` that leads to `run.command` runs no `*.md` line.

A file on another Mac is copied here whole, whatever is in it, and the line gets the copy, with that Mac in
`$AGT_SESSION_HOST`. The copy of a symbolic link is the file it leads to, under the name you clicked. A change to the
copy stays here, and copies over an hour old are removed at the next such click and when the app starts or quits, so
save what you want to keep somewhere else. The copy may be as large as the page of such a file, or 64 MB when no page
shows its kind. A larger one is not copied: of a log you get the page with its end, of any other file a message. A copy
that no page shows is marked as downloaded, so macOS may ask before it opens it or runs anything in it; one that cannot
be marked is given to no line. Each run is the event `opener.run`, also for hooks, with the `host` of such a copy, and
`keymap list` has the lines.

Settings ▸ Key Mapping ▸ Keyboard Layout, or `keyboard_layout` in `config.toml` with the id of a layout, such as
`com.apple.keylayout.US`, selects that layout whenever a window of the app has the keyboard. The one from before returns in other
apps and when the app quits; after a crash the app's layout stays. With `keyboard_layout_mode = "lock"`, as at first, a switch to
another layout inside the app is undone at once; with `"switch-on-focus"` it stays until you leave the app.

⌃1 and ⌃2 go to the first and the second pane of a split, wherever `keymap.conf` gives them to nothing else.

⌘W closes one thing at a time, whatever lies on top: a palette, dialog or question
([not one under Find](#find-in-a-terminal)), the zoom, the quick terminal (which it hides), the dashboard, a HUD, an
overlay, the scratch terminal (which it hides), the overlay of the pane in focus, and then the session with both its panes,
after a question when something runs in it. ⌘⌥W closes only the pane in focus.

A command from `keymap.conf` that is chosen in the palette or in the list of the title bar is about the session's own pane,
the one that has or last had the focus, whatever covers it. One started by a key is about the terminal the key was typed in:
in the scratch terminal it gets that one's directory, id and selection, and `scratch` in `AGT_PANE`. In an overlay it gets the
directory, id and name of the terminal under it, which is the pane it is over, or for one over the whole session the scratch
terminal while that shows and else the pane with the focus; the selection is that of the overlay. From the quick terminal,
which has no session, it is about the session of the window in front, as if chosen in the palette there.

`{AGT_X}` in the line of a command is `"${AGT_X}"` for the shell, whether it stands bare, inside `"…"` or inside `'…'`: always
one word, and never read as shell, since a title, a directory or a selection can hold anything. agterm puts the value itself
there. A command with `{AGT_X}` inside `$(…)`, `((…))`, backticks or `$'…'` is refused, and `keymap list` says so: write
`"$AGT_X"` there. A line that hands a value on to another shell, with `eval`, `sh -c` or `ssh`, has to quote it for that one.
Arithmetic of any kind runs what is in a value even inside quotes, for example `[[ … -gt … ]]`, `let`, the index of an array
or the offset in `${V:…}`: compare with `[ … -gt … ]`.

What another Mac lists is taken only with proper ids for its windows, workspaces and sessions; any other listing is refused.
Its questions are read by the rules for those of a script here, their text is shown plain, and an answer goes to that Mac
only. In the same way a host takes from an attached Mac only an answer that its question can have, for a question that Mac
has at that moment.

`AGT_SESSION_PWD` is the pane's directory, and the command starts there when that is a directory on this Mac, else in the
home folder. For a session of another Mac it is a path there, at first the one which that Mac lists for the session.
`AGT_SESSION_HOST` is the host of a session of another Mac. It is empty for a session of this Mac, and for a scratch terminal
or a split that runs on this Mac in the row of another Mac's session. `AGT_EVENT_HOST` is the host in the hooks of
`remote.opened` and `remote.closed`, and empty in all others.

The event `pane.focused` tells of a session whose focus went to its other pane and stayed there for a tenth of a second.
`progress` tells when the bar of a terminal starts, pauses, fails, resumes or goes away, and why it went; not of each
percentage. A bar goes away by itself 15 seconds after the last report.

## Menus and folders

The menus **File**, **View** and **Navigate** hold the commands of the palette with the keys they have now. A key that
follows another one, or the leader, or that a row of macOS has too, is not shown. A row is off where its command would do
nothing. Under a dialog, the dashboard or a zoomed terminal most are off, but not font sizes, the reloads, the zoom, Help
and what closes the dashboard. **File ▸ Open Recent** and ⇧⌘T reopen closed sessions and deleted workspaces in the window
that has their workspace, else in the one they were closed in, but not in another window that has a dialog, the dashboard
or a zoomed terminal open. In a remote window both are about what its host closed.
**Navigate ▸ Snoozed** has a submenu for each snoozed session of all windows: wake it, or change its time and what wakes it.

**File ▸ Rename Window…** and **Delete Window**, the same rows of the palette and the actions `rename_window` and
`delete_window` in `keymap.conf`, which have no key at first, are about the window in front, and do nothing from the quick
terminal. A window without a name goes by what it shows. An empty name leaves the one it has, and `window rename` and
`workspace rename` refuse one, while an empty `session rename` brings the session's automatic name back.

A window that you close, or `window close`, is kept with its sessions, whose shells run on. **File ▸ Open Window** lists all
windows, with a mark at the open ones, and the palette has a row **Open Window: …** for each closed one. `window select`
opens it too, connects it to its shells, and where one has ended starts a new one, with its pinned command or the one the
session was made with, but not with what else ran in it. With `AGTERM_BLOOD_HOLD=0` the shells end with the window. A click
on a notification of a closed window opens it again. `window list` has closed windows with `open: false`, `window rename`,
`window delete` and `zmx kill` take them, `window close` leaves one as it is, and any other command about one says to select
it first. Overlays and closed sessions that could still be undone end with the close. After a start the windows that were
open open again; when all were closed, the one closed last. **Delete Window** ends a window for good, with its shells. The
last one, open or closed, cannot be deleted. A window whose last session ends is gone as well, as here none is ever empty,
unlike in agterm; but when it was the only one open, the next start opens it and not a closed one.

`window new --minimized` opens a window in the Dock. After that, and after `window minimize`, commands without a target go
to a window that is not in the Dock, if there is one.

The Dock icon's menu acts on the window that had the focus last: a new session or window, the quick terminal, the
dashboard, up to ten recent sessions, and the sessions that need attention.

⌘O, or **Open Directory…** in the File menu, in the palette, in a workspace's menu and under the sidebar's **+**, picks a
directory for a new session. A folder dropped on the Dock icon, or given with `open -a AgtermBlood <path>`, becomes a
session in the window that had the focus last, or in a new one when none is left; a file opens the folder it lies in. A
remote window takes no folders, as its sessions run on the other Mac.

## Not there yet

- In a review: opening one from here over a session of another Mac (open it there), and one of a folder on another Mac
  than its own.
- The iPhone app. A host running the original agterm can't be attached.
- In a remote window: dragging a session in from another window.
- Files and pictures pasted into or dropped on a page that another Mac shows. In a markdown page of another Mac, links to
  other files do nothing.
- On a Files page: places to choose from.
- Italic text and bold code in an info line look like the rest:
  `ui` has no such fonts.
- The other keys of Ghostty in `ghostty.conf`, such as fallback fonts, `selection-foreground` and `minimum-contrast`, and a
  `command` with arguments.
- `agbloodctl` refuses `--op-id`, `--epoch`, `--expect-panes`, `--expect-scratch` and `--attach-pending`.
- On Linux an é typed as one character does not find one written as e and an accent, and such an accent counts towards the
  length of the text of a HUD.
- With no window open and a hotkey for the quick terminal in the settings, that one starts its shell at once, at home, and
  keeps it for its next show.
- No question is ever held for a phone. As in agterm without a paired one, `ask.agent` is checked and then answers `not
  presented`, and the agent asks in its terminal.
- What runs again after a start is typed as zsh, bash and fish read it, also in elvish and nushell, so there an argument
  with a quotation mark in it may not come out the same.
- A copied companion runs the same command lines; ids of the original session inside them stay as they are.
- The captions of the dashboard do not pulse.
- At most 512 sessions a window, scratch terminals and overlays included.
- A change made in the last second before `kill -9` may not be saved.
