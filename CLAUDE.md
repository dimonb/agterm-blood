# agterm-blood

A clone of agterm in the Blood language. Main branch: `master`. Commands: `Makefile`; features and control socket: `README.md`; the agterm version we follow and how to take its new changes: `UPSTREAM.md`.

## Blood
- `blood guide list`, `blood guide <topic>` - language, stdlib and UI reference; read it before guessing syntax
- Library sources (`ui`, `ui.terminal`, `vt`…) are in `~/.cache/blood/v1/pkgs/<hash>/`; find one by a known file: `ls ~/.cache/blood/v1/pkgs/*/text_field_tests.blood`
- Look for a ready component in `ui` before drawing or parsing by hand

## Checks
- `blood check` (~30 s cold), `make test` (~1 min), `make build` (~40 s), `make app` (~25 s warm); test and build can run in parallel
- `ctl/` is a package of its own, `agbloodctl`: `make check`, `make test` and `make lint` cover both; its installs write to `$HOME`, so try them only with a temporary one
- `make test-deep` - the suite under guard, asan and ubsan, and the seeded tests on 64 more seeds; run it after changes to `hold`, `keep`, `layout`, `tree` or input
- `blood test --seeds A:N` runs only tests with `(seed: u64)` and skips all others: never use it as the whole check
- `make test-tsan` reports races in `ui_metal_render_frame` (library `ui`) in one window-drag test on `master` too; only other reports matter
- `python3 tools/same-answers.py <old build> <new build> [seed]` (~1 min) asks two built apps the same 3000 requests and compares the answers: run it after a change to commands that must not alter any; one run at a time, it opens many web views
- `python3 tools/try-calls.py build/agterm-blood build/agbloodctl` (~1 min, macOS) calls methods of a page in a hidden app, and reviews an HTML page that tries to get out: run it after a change to `native/calls.m`, `native/pages.m`, `src/page_calls.blood` or `src/review_html_page.blood`, for a test has no web view, and the WebKit of `make test-pages` differs from the one of macOS
- `make test-rest` (10 s, macOS) tries the wait of the main loop: run it after a change to `agb_rest` or `agb_text` in `native/events.m`
- `make test-pages` (`make pages-tools` once before it: 500 MB in `build/`) does what a user does in the pages of reviews and files, in a headless WebKit with the real app at the other end: run it after a change to `src/review_page.blood`, `src/review_diff_page.blood`, `src/review_html_page.blood` or `src/viewer_page.blood`, and add a case to `tools/try-pages.py`; what only the web view of macOS does still needs a hidden app
- Property tests use `pkg/verify`; `ctt_app` and `ctt_broken` in `src/control_tests.blood` give a whole app without processes and check that it is consistent
- `make lint` fails on `master` too (~90 old findings): compare with the base commit, only new findings matter
- New tests start from `src/kit_tests.blood`: `provide { TsApp }`, `ts_app`, `ts_split`, `ts_window`, `ts_attach` for a row of another Mac, `ts_end` checks the whole app at the end. What a user or a script does is there too: `ts_run`, `ts_do`, `ts_key`, `ts_type`, `ts_click`. A test that cannot run on this system says `std.r#test.skip("why")`, never `return`: skipped tests are counted
- Render tests: `cht_model()` + `cht_render_a11y(m)` in `src/chrome_tests.blood`; key and mouse tests: `ts_key` and `ts_click`, or by what a pane is sent as in `src/pointer_tests.blood`

## See a change without touching the running app
- `AGTERM_BLOOD_STATE_DIR=<short dir> AGTERM_BLOOD_HIDDEN=1 AGTERM_BLOOD_HOLD=0 ./build/agterm-blood` - own state, settings and socket, no visible window
- Send one JSON line per connection to `<dir>/agterm.sock`: `{"cmd":"window.screenshot","args":{"path":"/abs.png"}}`; also `window.resize`, `window.input` (`kind`: key/mods/down/move/up, scroll by `x` and `y` over the last move, drop with `things`: `f`, `u`, `t` or `i` before a file, link, text or picture file, or hang to hold them there without a drop; `clip` sets or reads its own clipboard, menu with `menu` and `item`, or without `item` to read the menus, folder with `path` for the folder dialog, save with `path` for the dialog of a file of another Mac (`""` for Cancel, without `path` to read it), layout with `focus` and `to` for its made-up keyboard layouts, open with paths or `agterm://` links in `things`, outside for what a click would have given to the browser or Finder, dialog with an optional `button`, or with `picked` to answer the welcome dialog: `0` for Later, `1` for the skill, `2` for the hooks, `3` for both, `compose` with `text` and the bytes `from` and `to` it is at, and `commit` with `text`, for an input method, appearance with `to`: `light`, `dark` or nothing for the system's), `palette.open` (`list`: `themes` for the theme list), `pick.open`
- Screenshots are 2x: halve pixels to get `window.input` coordinates
- It cannot check a real keyboard, IME or window focus: ask the user to try those

## Gotchas
- `src/chrome.blood` draws the window; the palette is in `src/palette_view.blood`, Settings in `src/settings_view.blood`, the confirm dialog in `src/confirm.blood`, what each sheet and popup is drawn on in `src/sheet.blood`, shared helpers in `src/draw.blood`, the model and messages in `src/win_model.blood`. The input of overlays is `bt_handle_overlay_event` in `src/input.blood`
- Who has the keys, who gets typed text, what lies over a pane and why something may not open now: ask `src/front.blood`, and add no order of your own. `src/front_tests.blood` has the table of two things open at once; a new thing that takes keys gets its rows there
- Everything about another Mac is in `src/far*.blood`, and what a session here lets one show in `src/offer*.blood`. The head of `src/far.blood` says which prefix stands for what
- What lies over a window is `BtOverlay`, with all it needs in it. Put it there with `ov_open` and take it away with `ov_close` (`src/overlay.blood`), never by setting `overlay`: a script that waits for a picker is told there. What takes Return or Escape and comes up without the user is named in `fr_new` and asks `fr_early` first (`src/front.blood`)
- Take the mouse from a pane with `pt_take` (`src/pointer.blood`), which tells its program that its buttons are up, or cover it with `pt_cover`. `bt_clear_win_pointer_state` and the library's `Focus(false)` forget the buttons without a word
- What an action may do is its row in `ac_rule` (`src/actions.blood`): what may lie over the window while its menu row works, whether it opens a list, repeats, and what it changes. Whoever needs to know asks there and keeps no list of its own. An action that is a control request has its command and its word for `keymap.conf` in `ac_row`, any other its word in `KF_NAMED` (`src/conf.blood`)
- A review is data of `src/review.blood`, and the page over a session only names it by its id: it ends in `rw_end` alone (`src/review_place.blood`), and `rw_settle` finds those whose place is gone
- An HTML file under review (`src/review_html.blood`) is untrusted: it is drawn in a sandboxed frame of our own page, and the mouse never reaches it, for `.agv-cap` lies over it. Add nothing that lets the frame take a click, a key or a load
- A Files page (`src/files_page.blood`) is a cover whose `page` is the file on show and changes its kind with it; its `folder` tells it apart. The tree is `FvPage` in `BtWinModel.files`, found by the cover's id. The main thread never touches the folder: ask the reader (`src/folder_hub.blood`) and take the answer only with the number of the last question. Files and folders are read through `native/folder.c` alone, which opens a path inside the folder and follows no link out of it, and git is run by `fg_git` alone (`src/folder_read.blood`), with the settings of `fg_filters` where it compares: a repository's config can name programs, hooks among them, and a filter of the user's own, such as git-lfs, reads that config or loads code from the folder, so none runs: the files of git-lfs are compared with their pointers by `src/folder_lfs.blood`
- What changed in a file of a Files page is `src/file_changes.blood`; git's patch is read and drawn as in a review of a diff (`src/review_diff.blood`, `src/review_diff_page.blood`), whose script asks an `R` where the user is: `FC_SCRIPT` has one for this page. What shows is the path and whether it is compared, so ask `fv_settled` and not only for the path
- A request that the app writes for itself is made by `rq` (`src/request.blood`), never as JSON by hand
- Every text field takes its keys, clipboard and mouse from `src/textfield.blood`, with a `TfRule` for its limits
- Write no path of a drawn element (`ui.key("bt_root").child(…)`) outside the function for it, such as `sb_list_id()`, which stands beside the code that draws the element: a wrong path gives no error
- `ui` scene fields keep mouse selection to themselves and know only single clicks; the palette field sends the mouse to `ui.TextField.pointer_event`
- A focused scene field also moves the IME cursor; `bt_sync_cursor_and_ime` runs after present and must set it again. A field's unfinished text is in the model (`src/compose.blood`), and the scene gets a copy only while it draws the text it belongs to: a changed text makes it cancel the input method
- A function in `native/*.m` that Blood calls begins with `AGB_POOL` (`native/agb.h`): Blood's loop has no autorelease pool, and without it a closed page or window stays in memory until the app quits
- The user's app runs from `build/AgtermBlood.app` in the main checkout: rebuild it, but never restart it yourself
