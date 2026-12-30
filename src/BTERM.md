# `apps/bterm`

Standalone interactive terminal application (`bterm.main`, `namespace bterm`) hosting
[`pkg/ui/terminal`](../../pkg/ui/terminal/) in native `pkg/ui` windows with multi-window,
multi-tab, and resizable split-pane layouts, TOML configuration with live hot-reload and
Ghostty import, over 800 built-in themes, custom monospace font family and metric tuning, native
glass/opacity support, command palette, tabbed settings modal, close confirmations, optional
drop-down Quick Terminal with global hotkey, real monospace font measurement, clipboard
copy/paste (with configurable terminal-initiated clipboard write policy), IME preedit/cursor updates, accessibility
flushing and polite overlay announcements, `pkg/ui/desktop` (`ui.desktop.open_url`,
`ui.desktop.reveal_file` for local `LinkTarget.File` clicks and config reveal, and
`ui.desktop.notify` / `ui.desktop.dismiss_notification` for `OSC 9`, `OSC 777;notify`, and
single- and multi-chunk `OSC 99` notifications plus `p=close`), `OSC 9;4` progress strips and
`OSC 22` grid pointer shapes, shell integration (`OSC 133` prompt marks and `OSC 7` /
`9;9` CWD tracking, enabled by default via `shell_integration = true`), Kitty graphics and custom-glyph GPU media sync (`sync_gpu_media` /
`release_gpu_media`, animation deadline wakeups), double-width IME cursor sizing,
pending-submit present retries, post-exit status banners, and optional headless 2x PNG capture.

## Building & running

```sh
blood build --dev bterm.main -o /tmp/bterm
/tmp/bterm
/tmp/bterm --demo
/tmp/bterm --dir ~/code --dark
/tmp/bterm --config ~/.config/bterm/config.toml
/tmp/bterm --light --cmd "ls -la"
/tmp/bterm --demo --headless-mode splits --screenshot /tmp/bterm-splits.png
/tmp/bterm --demo --headless-mode settings --screenshot /tmp/bterm-settings.png
/tmp/bterm --demo --headless-mode palette --screenshot /tmp/bterm-palette.png
/tmp/bterm --version
```

### CLI flags

- `--demo` — Show the static ANSI/Unicode/vector showcase (interactive or `--screenshot`)
- `--cmd <command>` — Run a non-empty shell command instead of the default/login shell (empty exits `2`)
- `--dir <path>` — Start the shell in the given working directory
- `--config <path>` — Load and save TOML configuration at `<path>`
- `--dark` / `--light` — Override the configured theme with Blood Dark or Blood Light
- `--cols <n>` / `--rows <n>` — Target column/row count (default `100`x`30`; interactive windows resize after font measurement)
- `--screenshot <path>` — Render one headless 2x PNG of `--demo` and exit
- `--headless-mode <m>` — Initial view for `--demo --screenshot`: `terminal`, `settings`, `palette`, or `splits`
- `-V`, `--version` — Print version (`bterm 0.1.0`) and exit
- `-h`, `--help` — Print usage and exit

## Module map

| File | Prefix | Role |
|---|---|---|
| `args.blood` | `dm_` | Pure CLI parser, `VERSION`, and local-reveal/shell helpers |
| `notif.blood` | `dm_` | Pure `OSC 9`/`777` normalization and chunked `OSC 99` notification reassembly buffer |
| `themes.blood` | `bt_` `th_` | Pure theme catalog, this app's own 42 and the collection's, and `light:`/`dark:` resolver |
| `theme_data.blood` | `TD_` | The collection's themes, written by `tools/themes.py` |
| `theming.blood` | `th_` | Which theme is on screen: the config's, the system's appearance, the theme list's preview; the fonts to pick from |
| `layout.blood` | `ly_` | Pure arena-backed split-tree and tab workspace state machine keyed by stable IDs |
| `config.blood` | `cfg_` / `cw_` | The one list of the settings (`cfg_walk`), which reads, writes, flips and steps them; pure TOML config parser, comment-preserving editor, and renderer |
| `config_io.blood` | `cio_` | Filesystem persistence, atomic writes, change-polling reload, and the import from Ghostty |
| `redact.blood` | `dm_` | Stdio helpers and URL redaction for logs |
| `keymap.blood` | `km_` | Platform default bindings, user overrides, `HostEvent` matching, macOS hotkey mapping, and command-palette index/filter |
| `actions.blood` | `ac_` | One row per action: where it works, what its key does over a sheet, whether it repeats, what it changes, and the request behind it |
| `request.blood` | `rq` / `mn_` / `sl_` | The control requests that the app writes for itself |
| `transport.blood` | `dm_` / `bt_` | Local PTY launch, `OSC 7` CWD decoding, and shell-integration setup |
| `win_model.blood` | `bt_` / `Bt` | What a window shows (`BtWinModel`) and the messages it sends (`BtMsg`) |
| `draw.blood` | `ch_` | Drawing helpers: colors, fills, text styles, symbols, sheets, buttons |
| `chrome.blood` | `bt_` / `ch_` | Pure declarative window chrome, tab bar, split view and toasts |
| `palette_view.blood` | `palette_` / `ch_` | The command palette and the prompt on its card |
| `settings_view.blood` | `bt_settings_` / `ch_` | The settings modal, its rows and pages |
| `confirm.blood` | `ch_` | The confirm dialog |
| `worker.blood` | `dm_` / `bt_` | The worker that has every terminal (`bt_mux_worker_main`), and the step of one pane (`bt_mux_step`) |
| `wait.blood` | `dm_` / `bt_` | How the worker waits for its panes: a poller on macOS and Linux |
| `main.blood` | `dm_` / `bt_` | `bterm.main` entry point, app state (`BtApp`, `BtWin`) and main loop (`bt_run_app`) |
| `input.blood` | `bt_` | Keys, mouse, overlays and control messages: `bt_handle_host_event`, `bt_exec_action`, `bt_handle_msg` |
| `windows.blood` | `bt_` | Opening, laying out, presenting and closing windows, tabs and panes; the quick terminal |
| `settings.blood` | `bt_` | Applying themes, fonts and configuration to open windows, and saving changes |

## Notes & limitations

- **PTY worker:** one multiplexed `std.sys.Poll` worker serves every pane on macOS and Linux. When it cannot
  start, the app says why on stderr and exits with `1`; `--demo` runs have no programs and need no worker.
  How it waits is in `wait.blood` alone; on Windows, which has none yet, a timer can call the same step.
- **Configuration & hot-reload:** by default `bterm` loads and saves its TOML config at
  `$XDG_CONFIG_HOME/bterm/config.toml` or `~/.config/bterm/config.toml` (`%APPDATA%\bterm\config.toml`
  on Windows), or the path passed to `--config`. Interactive edits in Settings persist via
  comment-preserving atomic updates (`cio_save`), and external edits are polled every
  second or two, or three at rest. Headless `--demo --screenshot` runs without `--config` use `cfg_default()` for
  deterministic output.
- **Shell integration:** enabled by default (`shell_integration = true`; disable in Settings or
  `config.toml`). Stages hooks for Zsh, Bash, and Fish under the user cache directory (skipped when
  `HOME` is unset or empty) for `OSC 133` prompt marks and `OSC 7` / `9;9` CWD tracking.
- **Sizing (`--cols` / `--rows`):** interactive windows open hidden at an initial estimate,
  bind configured fonts, and call `Window.set_logical_size` once after measuring real monospace
  font metrics (applying `font_size`, `line_height`, `cell_width`, `padding_x`, and `padding_y`)
  so the PTY grid matches the requested dimensions. On macOS, windows use `tabbed: true` so
  `Cmd+W` is delivered to the app as `EV_KEY` to close what lies on top instead of closing the window.
- **Exit behavior:** in the multi-pane host, a pane whose child exits with status `0` closes
  automatically (closing its tab if last, its window if last, and exiting when no windows remain).
  Non-zero exits keep the pane open with an inline status banner until `Enter`, `Space`, or the
  close-pane shortcut. When started with `--cmd <command>` and that initial command exits on its
  own, `bterm` propagates its exit code (`128 + signal`
  for signals `1..=127`, `1` for unknown or out-of-range non-zero codes) once closed; screenshot
  write failures exit `1`, and killing a still-running command on close or settle exits `0`.
- **Password prompts & emoji icons:** local PTY sessions sample `line_mode()` every
  50 ms and enable `PaneState.set_password_input(true)` only for `LineMode.CanonicalNoEcho`.
  Color emoji `IconKind.Emoji` runs are gated on `Window.has_cap(ui.CAP_ICONS)`.
- **Screenshots (`--screenshot <path>`):** renders `--demo` (`terminal`, `settings`, `palette`,
  `splits`, or `sidebar`) and exits. A running app takes `window.screenshot` on its socket.
