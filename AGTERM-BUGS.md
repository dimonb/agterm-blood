# Bugs found in agterm

Collected while porting. Checked against `umputun/agterm` master `ae60bac8` (2026-12-30). Not reported upstream.

## 1. An empty `AGTERM_STATE_DIR` is taken as a path, not as unset

`ControlResolve.socketPath(stateDir:appSupport:)` falls back on `nil` only, so `""` yields the relative path
`agterm.sock`.

- **CLI, reproduced** with the installed `agtermctl`; the code is the same on master (`Commands.swift`, `socketPath`):
  `AGTERM_STATE_DIR= agtermctl version` prints `connect(agterm.sock) failed: No such file or directory`.
  With a socket of that name in the current directory it would talk to that one instead.
- **Release app, from reading the code only:** `agtermApp.init` maps the value straight to `URL(fileURLWithPath: "")`, the
  current directory, so state files would go there. `GhosttyApp`, `LiveBundle`, `ZmxLaunch` and
  `WatermarkStorage` do the same.
- Other readers treat empty as unset: `isCustomStateDirectory`, `DebugStateDirectory.adopted`, `ServerConfiguration`.

Fix: read the variable in one place that drops an empty value.

## 2. A font key in a dashboard with a size of its own changes the terminal for good

`dashboardFontOverride` is meant to be gone when the dashboard closes, and never to reach `session.fontSize`. A step on such
a cell breaks both. From reading the code only, not tried:

- libghostty marks a size changed by `increase_font_size` as adjusted, and `Surface.updateConfig` then keeps it. So the
  config that `dashboardFontOverride = nil` applies does not bring the terminal's own size back.
- The same update reports the cell size again. `reportFontSize` compares it with `pendingFontRestore`, finds another one
  and saves the size of the cell as that of the session.

Fix: run `reset_font_size` on the surface before the override is cleared, and drop the reports until the size is back.

## 3. The counter of Find starts at 0, at the newest match

From reading the code only, not tried. `GhosttyCallbacks` and `Session.searchSelected` take the number of
`SEARCH_SELECTED` as 1-based. libghostty 1.4.0 reports it 0-based and counted from the newest match, so
`Session.searchDisplayText` says "0 of 5" at the newest of five matches and "4 of 5" at the oldest, and never "5 of 5".

Fix: show `total - selected`, which is 1 at the oldest match and `total` at the newest.
