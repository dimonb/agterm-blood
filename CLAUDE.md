# agterm-blood

A clone of agterm in the Blood language. Main branch: `master`. Commands: `Makefile`; features and control socket: `README.md`; the agterm version we follow and how to take its new changes: `UPSTREAM.md`.

## Blood
- `blood guide list`, `blood guide <topic>` - language, stdlib and UI reference; read it before guessing syntax
- Library sources (`ui`, `ui.terminal`, `vt`…) are in `~/.cache/blood/v1/pkgs/<hash>/`; find one by a known file: `ls ~/.cache/blood/v1/pkgs/*/text_field_tests.blood`
- Look for a ready component in `ui` before drawing or parsing by hand

## Checks
- `blood check` (~30 s cold), `make test` (~1 min), `make build` (~40 s), `make app` (~25 s warm); test and build can run in parallel
- `ctl/` is a package of its own, `agbloodctl`: `make check`, `make test` and `make lint` cover both; its installs write to `$HOME`, so try them only with a temporary one
- `make lint` fails on `master` too (~90 old findings): compare with the base commit, only new findings matter
- Render tests: `cht_model()` + `cht_render_a11y(m)` in `src/chrome_tests.blood`; key and mouse tests: `bt_handle_overlay_event` in `src/main_tests.blood`

## See a change without touching the running app
- `AGTERM_BLOOD_STATE_DIR=<short dir> AGTERM_BLOOD_HIDDEN=1 AGTERM_BLOOD_HOLD=0 ./build/agterm-blood` - own state and socket, no visible window
- Send one JSON line per connection to `<dir>/agterm.sock`: `{"cmd":"window.screenshot","args":{"path":"/abs.png"}}`; also `window.resize`, `window.input` (`kind`: key/down/move/up, drop with `paths`, menu with `menu` and `item`, dialog with an optional `button`), `palette.open`, `pick.open`
- Screenshots are 2x: halve pixels to get `window.input` coordinates
- It cannot check a real keyboard, IME or window focus: ask the user to try those

## Gotchas
- Overlays are drawn in `src/chrome.blood`; their input is `bt_handle_overlay_event` in `src/input.blood`
- `ui` scene fields keep mouse selection to themselves and know only single clicks; the palette field sends the mouse to `ui.TextField.pointer_event`
- A focused scene field also moves the IME cursor; `bt_sync_cursor_and_ime` runs after present and must set it back
- The user's app runs from `build/AgtermBlood.app` in the main checkout: rebuild it, but never restart it yourself
