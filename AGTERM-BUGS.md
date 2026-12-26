# Bugs found in agterm

Collected while porting. Checked against `umputun/agterm` master `4b799194` (2026-12-26). Not reported upstream.

## 1. An empty `AGTERM_STATE_DIR` is taken as a path, not as unset

`ControlResolve.socketPath(stateDir:appSupport:)` falls back on `nil` only, so `""` yields the relative path
`agterm.sock`.

- **CLI, reproduced** with the installed `agtermctl`; the code is the same on master (`Commands.swift`, `socketPath`):
  `AGTERM_STATE_DIR= agtermctl version` prints `connect(agterm.sock) failed: No such file or directory`.
  With a socket of that name in the current directory it would talk to that one instead.
- **Release app, from reading the code only:** `agtermApp.init` maps the value straight to `URL(fileURLWithPath: "")`, the
  current directory, so state files would go there. `GhosttyApp`, `ZmxLaunch` and `WatermarkStorage` do the same.
- Other readers treat empty as unset: `isCustomStateDirectory`, `DebugStateDirectory.adopted`, `ServerConfiguration`.

Fix: read the variable in one place that drops an empty value.
