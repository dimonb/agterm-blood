# agterm-blood

A clone of [agterm](https://github.com/umputun/agterm) written in Blood: a macOS terminal with a tree of
workspaces, sessions and companion sessions, which scripts and agents control over a unix socket.
The terminal itself is Blood's `bterm`; see `NOTICE.md`. Which version of agterm it follows, and how newer changes get
here: `UPSTREAM.md`.

## Requirements

Blood 0.0.24 from its `dev` branch, commit
[`e9efb957`](https://github.com/anomalyco/blood/commit/e9efb9577fbda03aaba94dcef6adea8b63aea8d2): the commit the
libraries in `package.blood` are pinned to, and the one this version was built and tested with on macOS. Move the
compiler and the pins together: Blood has no backward compatibility before 1.0, and 0.0.23 libraries do not pass the
0.0.24 checks. Released compilers have not been tried.

`blood --version` prints `0.0.24` for the release too, so it does not tell the two apart. To build this one:

    tools/build-blood.sh DIR

It takes the commit from `package.blood`, builds it with the released compiler named in that commit's
`.github/release/seed.json`, and leaves `blood` and `std-store` in `DIR`; keep them side by side. On an x86-64 CPU
without AVX2 set `BLOOD_CPU=generic`, both for building the compiler and for every program it builds.

CI (`.github/workflows/ci.yml`) does the same on Linux and caches the result until the pinned commit changes. It runs
`make check`, `make test` and `make linux` on every pull request. The macOS parts, `native/*.m` and `make app`, are not
built there.

`make app` also needs Xcode 26 for the icon.

## Run

    make run      # development build
    make app      # optimized build/AgtermBlood.app
    make test

State and the socket live in `~/Library/Application Support/agterm-blood`; settings in
`~/.config/agterm-blood/config.toml`. `AGTERM_BLOOD_STATE_DIR` moves the state directory (keep it short:
socket paths stop at 104 bytes). A second instance on the same directory refuses to start.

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

It speaks agterm's protocol, so agterm's own CLI drives it:

    agtermctl tree --socket ~/Library/Application\ Support/agterm-blood/agterm.sock

Shells inside it get their own `AGTERM_*` variables, `AGTERM_STATE_DIR` included, so `agtermctl` there needs no
`--socket` and never reaches a real agterm running beside it. The CLI of an agterm in `/Applications` or
`~/Applications` is on their PATH. So agterm's agent skill and agent status hooks, installed from agterm's Help menu,
work here unchanged.

| Area | Commands |
|---|---|
| Read | `version` `tree` `window.list` `events.read` |
| Sessions | `session.new` `.duplicate` `.close` `.select` `.go` `.rename` `.move` `.flag` `.context` `.seen` `.collapse` `.expand` `.status` `.reveal` `.tint` `.info` `.progress` `.snooze` `.unsnooze` `.undo` `.restart` `.restore` `.terminate` `.close.checked` |
| Closed sessions | `recent.list` `.open` `.clear` |
| Companions | `session.companion.new` `.duplicate` `.move` `.promote` `.convert` |
| Text | `session.type` `.text` `.copy` `.paste` `.paste.text` `.selectall` `.search` |
| Panes | `session.split` `.split.close` `.split.close.pane` `.focus` `.resize` `.swap` `.scratch` `surface.cursor` `surface.zoom` |
| Overlays | `session.overlay.open` `.close` `.result` `.resize` `.hide` `.show` `.toggle` `.text` `.copy`, over the session or with `--pane` over one pane |
| Pages | `session.overlay.open` with `--html` `--url` `--markdown` `--text` `--image`, then `.page` `.reload` `.navigate` `.submit` `.result --page`; `.search` `.wrap` `.follow` `.files` `.changes` `.expand` on text and markdown pages; `session.page` `session.companion.page`; `sidebar.panel.open` `.close` `.reload` `.collapse` `.expand` `.height`; `insert` `insert.submit` `browser.links` `browser.clear` |
| Looks | `session.background` with an image, a text or a color; `dashboard` |
| Talking to the user | `notify` `session.hud.open` `.update` `.close` `pick.open` `.result` `.cancel` `ask.open` `.result` `.cancel` `.agent` `question.answer` `.presence` |
| Talking to other agents | `msg.send` `.read` `.ack` |
| Other Macs | `remote.list` `zmx.tree` `zmx.attach` `.attach.group` `session.remote.new` `session.reconnect` `window.remote.open` `.reconnect` `.dismiss` `session.detach` `.reattach` `workspace.detach` `.reattach` |
| Workspaces | `workspace.new` `.rename` `.select` `.go` `.move` `.delete` `.collapse` `.expand` `.focus` `.filter` `.flag` `.tint` |
| Window | `window.new` `.select` `.go` `.close` `.delete` `.rename` `.resize` `.move` `.zoom` `.fullscreen` `.minimize` `sidebar` `sidebar.width` `.mode` `.expand` `.collapse` `.density` `.workspace-weight` `.flagged-layout` `.projection.set` `.projection.show` `.projection.delete` |
| Shell holders | `zmx.list` `.screen` `.prune` `.kill` `.kill.pane` `restore.mode` `.capture` `.clear` |
| App | `quick` `quick.type` `.text` `font.inc` `.dec` `.reset` `theme.set` `.list` `config.reload` `keymap.reload` `.list` `.run` `hooks.reload` `.list` |

Three commands are this app's own: `window.screenshot` with an absolute `path`; `palette.open`, which opens the
command palette on a `query`; and `window.input`, which feeds mouse and key events to a window started with
`AGTERM_BLOOD_HIDDEN=1` (tests only), and drops files on it. Such a window keeps web logins apart from the normal ones.

Refused with the reason: `update.check`, since a build from source has no update feed, and the steps of the original's
own link between Macs, which this app replaces: `zmx.present` `catalog.op` `catalog.subscribe`
`session.overlay.job.run` `session.overlay.page.serve` `session.companion.page.attach` `debug.appearance`.

## Notifications

A program asks for one with OSC 9, 777 or 99, a script with `agtermctl notify`. A click goes to the session it came
from. The session on screen posts none, except through `notify`, and a snoozed one stays quiet. Coming to a session
takes its notifications out of Notification Center. macOS has to allow them for AgtermBlood in System Settings ▸
Notifications; while it does not, they are dropped without a word.

## Agent status

`agtermctl session status` marks a session `active`, `completed` or `blocked`, with `--color '#rrggbb'`, `--shape` and
`--blink` if wanted. Under Reduce Motion nothing blinks. Each pane has its own status: the row shows the one that is
blocked, else the last report, and goes back to a pane still at work when another is done. Selecting the session puts
the focus into the pane that waits.

Typing in a pane ends its `blocked` or `completed`; Esc and Ctrl+C also end its `active`. `session status idle` without
`--pane` clears the whole session. A status set again with nothing new sends no event.

## Shells outlive the app

Every session's shell runs under a small process of this same program (`agterm-blood __hold`), so it goes on
when the app quits, crashes or is replaced, and the next start finds it again with its history.
Closing a session ends its shell. Scratch terminals, overlays and the quick terminal end with the app.
`AGTERM_BLOOD_HOLD=0` turns this off.

A closed session stays in `recent.list` (the last 20). For 15 seconds its shells keep running, and
`session.undo` or `recent.open` brings them back; after that a reopened session starts new ones.

`zmx.list` shows these processes, `zmx.screen` prints one's screen without joining it, and `zmx.prune` ends the
ones no pane belongs to. There is no server to restart, so `zmx.reset` is refused.

After a reboot the shells are gone. A pane shown again then gets a new shell, which runs the line pinned with
`session.restore`, else the program that was in front when the app last looked: every five minutes and at quit.
Programs named in `restore-denylist.conf`, one a line, never run again by themselves; without the file these are
`tmux`, `screen` and `zellij`. `restore.mode` picks what the next launch does: `live` as above, `rerun` keeps no
shells and starts the programs again, `none` does neither.

## Sessions on other Macs

A session of another Mac that runs agterm-blood opens here as a row with a cloud: the same shell, shown in both
places. List the hosts in `remotes.conf` in the config directory, one ssh destination per line with an optional
label, then press ⇧⌘R or right-click a workspace ▸ Attach Remote…, pick New Remote Session… in the command
palette, or use the CLI:

    agtermctl zmx tree studio.local
    agtermctl zmx attach studio.local SESSION --companions
    agtermctl session new --remote studio.local

- ssh has to log in without asking. The host needs `agterm-blood` in `~/.local/bin`, `/usr/local/bin` or
  `/opt/homebrew/bin`, or `AgtermBlood.app` in `/Applications` or `~/Applications`.
- Name, status, context, badge and a split opened there show here too. The terminal takes the size of whoever
  typed last.
- A new name, a cleared status and a badge seen here go to the other Mac too. Selecting the row or typing in it ends
  its status when that would end it there. A rename needs the connection; an empty name brings back the automatic one.
- When the connection drops, the row's cloud is slashed, the line under it says why, and the pane keeps its last
  screen under a panel with ssh's own message. It connects again by itself; any key, a click on the panel or
  right-click ▸ Retry Connection does it at once. `tree` has the same under `presentation`.
- When the ssh agent refuses to sign, as after a declined Touch ID prompt, nothing is tried again until you ask.
  When only one pane's own login was refused, the others go on, but that Mac is not told of badges and statuses seen
  here until you ask or the connection is made anew.
- Closing the row here ends nothing there; closing the session there closes the row, once its undo time is over.
  `agtermctl session close --terminate` closes it there too, and the row goes when that Mac confirms. It can be undone
  only there, within its undo time.
- `session new --remote` takes `--cwd`, `--command`, `--no-select`, `--origin-window` and a workspace there. It refuses
  `--name`, `--wait`, a tint and a place.
- A new companion or scratch of such a row is a local shell.
- `agterm-blood --serve` runs without a window, for a Mac nobody sits at. It is the same program with the same
  state, socket and commands, so its sessions show up in `agtermctl zmx tree HOST`.
- `AGTERM_BLOOD_SSH` names another program to run in place of `ssh`.

A remote window shows a whole window of another Mac: `agtermctl window remote open studio.local`, right-click a
workspace ▸ Open Remote Window…, or pick it in the command palette. Creating, renaming, moving, flagging and closing
sessions and workspaces there act on that Mac, and its own changes show up here. ⌘W and Detach only hide a session
here and leave it running; Detached Sessions… or `session reattach` brings it back, and Terminate ends it. While the
Mac can't be reached the last sidebar stays, with the reason on top.

## Paste and drop

Files copied in Finder and pasted with ⌘V or `agtermctl session paste`, or dropped on a terminal, arrive as their paths,
several ones with a space between, with a backslash before every character a shell would read as its own. Text pastes as
text. A drop goes to the pane under the pointer and leaves the keyboard where it was. A question, a palette, the
dashboard, a page's title strip and the find bar let no drop through. When a name has a line end or another control
character in it, nothing is pasted and a message says so.

A session of another Mac takes no files yet: they are on this one, and a message says so.

## Pages

A page is a `WKWebView` over the session (`native/native.m`). Its JavaScript is off without `--js`. An HTML file
reads other files only inside `--cwd`, and drives the terminal through `data-agterm` tags or `agterm.request`;
a web address gets no such bridge. Links leaving the page open in the browser after a question.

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
| `e` | lay out JSON Lines, CSV and TSV records, or show them as written |
| `F` | follow a log, or pause |
| `G` or End, `g` or Home | in a log: go to the end and follow, go to the top and pause |
| Esc, ⌘. | close the list, else Find, else the page |

Esc closes picture and PDF pages too. HTML pages, web addresses and page sessions keep it, but a page opened with
`--url` and `--esc close` or `--esc hide` closes or hides on an Esc the site leaves unused. Where Esc closes or hides a
page, ⌘. does the same, ahead of any `keymap.conf` line for it; a markdown page session keeps ⌘. for its list and Find.
⌘F over any page never searches the terminal behind it.

A followed log shows at most the last 2 MB of its file. Markdown shows png, jpg, gif and webp pictures from the file's
own folder; any other picture is its description.

## Dashboard

⌘⇧G, or `agtermctl dashboard`, lays a grid of up to nine live terminals over the window. Arrows move the
highlight, Enter or a click goes to that session and pane, Esc leaves. While it is open its terminals have the
size of their cells.

## Keys, commands and hooks

⌃P, or `session_palette` in `keymap.conf`, lists the sessions by name with their workspace and status, folded ones
too; Return goes to one, and the same key closes the list. The shell gets ⌃P in the quick terminal, and everywhere
after `map ctrl+p unbind` or once `session_palette` has another key. ⇧⌘P opens the commands and themes. Every palette
finds letters in order, not only side by side: `nwsp` is New Workspace.

The keys follow agterm: ⇧⌘T reopens the last closed session, ⌘Z undoes a close made in the window while its shells
still run, ⇧⌘J hides and shows the overlays, ⌘R reloads the page in focus, ⌘[ and ⌘] go back and forward, ⌃⌥↑ and ⌃⌥↓
step through the sessions that need attention, ⌃` is the quick terminal, ⇧⌘R attaches a remote session and ⌃⌘F is full
screen. With no close to undo or no page in focus ⌘Z and ⌘R go to the shell. Unlike in agterm, ⌘Z also takes back a
close made in a window that is gone since. The command palette lists every action with its key. As in agterm, it
leaves out some that have nothing to act on, such as Close Split without a split.

Cmd+Backspace, Cmd+Left and Cmd+Right erase the line and go to its ends; Opt+Backspace, Opt+Left and Opt+Right
do the same by words. The bytes are the ones Ghostty sends. `[keys]` in `config.toml` rebinds them.

`keymap.conf` and `hooks.conf` in `~/.config/agterm-blood` (`config/` inside `AGTERM_BLOOD_STATE_DIR` when that is
set) use agterm's formats: `map`, `command`, alternatives with `|`, sequences such as `ctrl+a>g`, `--repeat`,
`--error-hud`, `global-hotkey` for the quick terminal, and `on <kind> <shell line>`. `agtermctl keymap reload` and `hooks reload` apply an edit;
`keymap list` and `hooks list` show what was understood, with a diagnostic for every line that was not.
In `keymap.conf` a `#` after a blank starts a comment, outside quotes. When two lines ask for the same keys the last one
gets them, and `keymap list` names both. A line there wins over a built-in key; one that binds nothing leaves the
default key.

## Not there yet

- The iPhone app. A host running the original agterm can't be attached.
- In a remote window: pages as sessions, `session.swap`, dragging a session in from another window.
- Files pasted into or dropped on a session of another Mac; an image pasted as a file; text, links and pictures dropped on
  a terminal.
- Folders dropped on the sidebar.
- Files dropped on a page, `--width` and `--height`; `--diff` (a `.diff` or `.patch` file opens with
  `--text`), syntax colors; markdown in a HUD or an info line.
- `open` lines in `keymap.conf`; `--error-pane`; zooming the quick terminal. The actions `rename_window`,
  `delete_window`, `open_directory`, `go_to_snoozed`, `show_attention`, `edit_flagged_sessions` and
  `edit_focused_workspaces`. The hook kinds `pane.focused`, `progress`, `remote.*` and `opener.run`.
- No question is ever held for a phone: `ask.agent` answers `not presented`, and the agent asks in its terminal.
- A copied companion runs the same command lines; ids of the original session inside them stay as they are.
- A page over one pane is out of sight while a floating overlay is open over its session, and a HUD is drawn below it.
- The dashboard sizes text the same for every session that has no size of its own, and its captions do not pulse.
- `recent.list` keeps sessions only, not deleted workspaces. A closed window is not kept.
- `session.duplicate`, `session.companion.duplicate` and `session.restart` refuse a session attached from another Mac.
- At most 512 sessions a window, scratch terminals and overlays included.
- A change made in the last second before `kill -9` may not be saved.
