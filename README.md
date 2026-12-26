# agterm-blood

A clone of [agterm](https://github.com/umputun/agterm) written in Blood: a macOS terminal with a tree of
workspaces, sessions and companion sessions, which scripts and agents control over a unix socket.
The terminal itself is Blood's `bterm`; see `NOTICE.md`.

## Run

    make run      # development build
    make app      # optimized build/agterm-blood.app
    make test

State and the socket live in `~/Library/Application Support/agterm-blood`; settings in
`~/.config/agterm-blood/config.toml`. `AGTERM_BLOOD_STATE_DIR` moves the state directory (keep it short:
socket paths stop at 104 bytes). A second instance on the same directory refuses to start.

## Control

It speaks agterm's protocol, so agterm's own CLI drives it:

    agtermctl tree --socket ~/Library/Application\ Support/agterm-blood/agterm.sock

Shells inside it get their own `AGTERM_*` variables, `AGTERM_STATE_DIR` included, so `agtermctl` there needs no
`--socket` and never reaches a real agterm running beside it.

| Area | Commands |
|---|---|
| Read | `version` `tree` `window.list` `events.read` |
| Sessions | `session.new` `.duplicate` `.close` `.select` `.go` `.rename` `.move` `.flag` `.context` `.seen` `.collapse` `.expand` `.status` `.reveal` `.tint` `.info` `.progress` `.snooze` `.unsnooze` `.undo` |
| Closed sessions | `recent.list` `.open` `.clear` |
| Companions | `session.companion.new` `.move` `.promote` `.convert` |
| Text | `session.type` `.text` `.copy` `.paste` `.paste.text` `.selectall` `.search` |
| Panes | `session.split` `.split.close` `.focus` `.resize` `.swap` `.scratch` `surface.cursor` |
| Overlays | `session.overlay.open` `.close` `.result` `.resize` `.hide` `.show` `.toggle` `.text` `.copy` |
| Pages | `session.overlay.open` with `--html` `--url` `--markdown` `--text` `--image`, then `.page` `.reload` `.navigate` `.submit` `.result --page` |
| Talking to the user | `notify` `session.hud.open` `.update` `.close` `pick.open` `.result` `.cancel` `ask.open` `.result` `.cancel` |
| Talking to other agents | `msg.send` `.read` `.ack` |
| Other Macs | `remote.list` `zmx.tree` `zmx.attach` `.attach.group` `session.remote.new` `session.reconnect` |
| Workspaces | `workspace.new` `.rename` `.select` `.go` `.move` `.delete` `.collapse` `.expand` `.focus` `.filter` `.flag` `.tint` |
| Window | `window.new` `.select` `.go` `.close` `.delete` `.rename` `.resize` `.move` `.zoom` `.fullscreen` `.minimize` `sidebar` `sidebar.width` `.mode` `.expand` `.collapse` |
| App | `quick` `quick.type` `.text` `font.inc` `.dec` `.reset` `theme.set` `.list` `config.reload` `keymap.reload` `.list` `.run` `hooks.reload` `.list` |

Two commands are this app's own: `window.screenshot` with an absolute `path`, and `window.input`, which feeds
mouse and key events to a window started with `AGTERM_BLOOD_HIDDEN=1` (tests only). Any other command answers
`unsupported command`.

## Shells outlive the app

Every session's shell runs under a small process of this same program (`agterm-blood __hold`), so it goes on
when the app quits, crashes or is replaced, and the next start finds it again with its history.
Closing a session ends its shell. Scratch terminals, overlays and the quick terminal end with the app.
`AGTERM_BLOOD_HOLD=0` turns this off.

A closed session stays in `recent.list` (the last 20). For 15 seconds its shells keep running, and
`session.undo` or `recent.open` brings them back; after that a reopened session starts new ones.

## Sessions on other Macs

A session of another Mac that runs agterm-blood opens here as a row with a cloud: the same shell, shown in both
places. List the hosts in `remotes.conf` in the config directory, one ssh destination per line with an optional
label, then right-click a workspace ▸ Attach Remote…, bind `attach_remote` or `new_remote_session` in
`keymap.conf`, or use the CLI:

    agtermctl zmx tree studio.local
    agtermctl zmx attach studio.local SESSION --companions
    agtermctl session new --remote studio.local

- ssh has to log in without asking. The host needs `agterm-blood` in `~/.local/bin`, `/usr/local/bin` or
  `/opt/homebrew/bin`, or the app in `/Applications` or `~/Applications`.
- Name, status, context, badge and a split opened there show here too. The terminal takes the size of whoever
  typed last.
- When the connection drops, the pane keeps its last screen and connects again by itself. Closing the row here
  ends nothing there; closing the session there closes the row, once its undo time is over.
- A new companion or scratch of such a row is a local shell.
- `agterm-blood --serve` runs without a window, for a Mac nobody sits at. It is the same program with the same
  state, socket and commands, so its sessions show up in `agtermctl zmx tree HOST`.
- `AGTERM_BLOOD_SSH` names another program to run in place of `ssh`.

## Pages

A page is a `WKWebView` over the session (`native/native.m`). Its JavaScript is off without `--js`. An HTML file
reads other files only inside `--cwd`, and drives the terminal through `data-agterm` tags or `agterm.request`;
a web address gets no such bridge. Links leaving the page open in the browser after a question.

## Keys, commands and hooks

Cmd+Backspace, Cmd+Left and Cmd+Right erase the line and go to its ends; Opt+Backspace, Opt+Left and Opt+Right
do the same by words. The bytes are the ones Ghostty sends. `[keys]` in `config.toml` rebinds them.

`keymap.conf` and `hooks.conf` in `~/.config/agterm-blood` (`config/` inside `AGTERM_BLOOD_STATE_DIR` when that is
set) use agterm's formats: `map`, `command`, alternatives with `|`, sequences such as `ctrl+a>g`, `--repeat`,
`--error-hud`, and `on <kind> <shell line>`. `agtermctl keymap reload` and `hooks reload` apply an edit;
`keymap list` and `hooks list` show what was understood, with a diagnostic for every line that was not.

## Not there yet

- The iPhone app, remote windows (`window.remote.*`). A host running the original agterm
  can't be attached.
- Overlays over one split pane; pages as sessions, companions or sidebar panels; files dropped on a page; PDF,
  diff and log-following pages, syntax colors, pictures inside markdown; markdown in a HUD or an info line.
- `global-hotkey` and `open` lines in `keymap.conf`; `--error-pane`; the dashboard; session backgrounds;
  `surface.zoom`; `session.restart`. The hook kinds `pane.focused`, `progress`, `remote.*` and `opener.run`.
- `recent.list` keeps sessions only, not deleted workspaces. A closed window is not kept.
- `--serve` on Linux is written but has not been built there yet.
- At most 512 sessions a window, scratch terminals and overlays included.
- A change made in the last second before `kill -9` may not be saved.
