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
| Sessions | `session.new` `.duplicate` `.close` `.select` `.go` `.rename` `.move` `.flag` `.context` `.seen` `.collapse` `.expand` `.expand` `.status` `.reveal` `.tint` `.info` `.progress` `.snooze` `.unsnooze` `.undo` |
| Closed sessions | `recent.list` `.open` `.clear` |
| Companions | `session.companion.new` `.move` `.promote` `.convert` |
| Text | `session.type` `.text` `.copy` `.paste` `.paste.text` `.selectall` `.search` |
| Panes | `session.split` `.split.close` `.focus` `.resize` `.swap` `.scratch` `surface.cursor` |
| Overlays | `session.overlay.open` `.close` `.result` `.resize` `.hide` `.show` `.toggle` `.text` `.copy`, over the session or with `--pane` over one pane |
| Pages | `session.overlay.open` with `--html` `--url` `--markdown` `--text` `--image`, then `.page` `.reload` `.navigate` `.submit` `.result --page`; `.search` `.wrap` `.follow` `.files` `.changes` `.expand` on text and markdown pages; `session.page` `session.companion.page`; `sidebar.panel.open` `.close` `.reload` `.collapse` `.expand` `.height` |
| Looks | `session.background` with an image, a text or a color; `dashboard` |
| Talking to the user | `notify` `session.hud.open` `.update` `.close` `pick.open` `.result` `.cancel` `ask.open` `.result` `.cancel` |
| Talking to other agents | `msg.send` `.read` `.ack` |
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

## Pages

A page is a `WKWebView` over the session (`native/native.m`). Its JavaScript is off without `--js`. An HTML file
reads other files only inside `--cwd`, and drives the terminal through `data-agterm` tags or `agterm.request`;
a web address gets no such bridge. Links leaving the page open in the browser after a question.

A page can also be a session or a companion of its own, or sit at the bottom of the sidebar. Those are saved: a
relaunch loads them again from their file or address.

Text and markdown pages have a viewer of their own (`src/viewer.blood`). In a page `/` finds, `n` and `N` step through
the matches, `w` wraps long lines, `e` lays out JSON Lines, CSV and TSV records, `[` and `]` step through a diff's
changes, `F` follows a log. A followed log shows at most the last 2 MB of its file. Markdown shows png, jpg, gif and webp
pictures from the file's own folder; any other picture is its description.

## Dashboard

⌘⇧G, or `agtermctl dashboard`, lays a grid of up to nine live terminals over the window. Arrows move the
highlight, Enter or a click goes to that session and pane, Esc leaves. While it is open its terminals have the
size of their cells.

## Keys, commands and hooks

`keymap.conf` and `hooks.conf` in `~/.config/agterm-blood` (`config/` inside `AGTERM_BLOOD_STATE_DIR` when that is
set) use agterm's formats: `map`, `command`, alternatives with `|`, sequences such as `ctrl+a>g`, `--repeat`,
`--error-hud`, and `on <kind> <shell line>`. `agtermctl keymap reload` and `hooks reload` apply an edit;
`keymap list` and `hooks list` show what was understood, with a diagnostic for every line that was not.

## Not there yet

- Remote sessions, the iPhone app, `agterm-server`.
- Files dropped on a page, pages closed with Esc, `--width` and `--height`; PDF pages, `--diff` (a `.diff` or `.patch` file opens with `--text`), syntax colors; markdown in a HUD or an info line.
- `global-hotkey` and `open` lines in `keymap.conf`; `--error-pane`;
  `surface.zoom`; `session.restart`. The hook kinds `pane.focused`, `progress`, `remote.*` and `opener.run`.
- A page over one pane is out of sight while a floating overlay is open over its session, and a HUD is drawn below it.
- The dashboard sizes text the same for every session that has no size of its own, and its captions do not pulse.
- `recent.list` keeps sessions only, not deleted workspaces. A closed window is not kept.
- At most 512 sessions a window, scratch terminals and overlays included.
- A change made in the last second before `kill -9` may not be saved.
