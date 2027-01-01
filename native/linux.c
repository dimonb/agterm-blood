// Linux has no windows or web views here, only `--serve`: these calls find nothing. Nor is there a reader of
// the programs in the panes yet, so `session.restart`, the replay after a reboot and the programs in `tree` need a Mac, as
// does the commit in `version`, which is in the app's bundle.

#include "agb.h"
#include <stddef.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

uint64_t agb_rest(uint64_t a0) { (void)a0; return 0; }
void agb_term_wakes(void) {}
void agb_taken_mark(void) {}
uint64_t agb_taken_more(void) { return 0; }
void agb_end_with(const void *a0, size_t a1) { (void)a0; (void)a1; }
uint64_t agb_claim(const void *a0, size_t a1, uint64_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
uint64_t agb_window_seen(uint64_t a0) { (void)a0; return 2; }
uint64_t agb_page_open(uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4, const void *a5, size_t a6, const void *a7, size_t a8, const void *a9, size_t a10, const void *a11, size_t a12, const void *a13, size_t a14) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; (void)a7; (void)a8; (void)a9; (void)a10; (void)a11; (void)a12; (void)a13; (void)a14; return 0; }
void agb_page_dress(uint64_t a0, uint64_t a1, const void *a2, size_t a3, const void *a4, size_t a5, const void *a6, size_t a7) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; (void)a7; }
void agb_page_label(uint64_t a0, const void *a1, size_t a2, const void *a3, size_t a4, const void *a5, size_t a6) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; }
void agb_page_steps(uint64_t a0, uint64_t a1, uint64_t a2) { (void)a0; (void)a1; (void)a2; }
void agb_page_switch(uint64_t a0, uint64_t a1, const void *a2, size_t a3, const void *a4, size_t a5, const void *a6, size_t a7) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; (void)a7; }
void agb_page_branch(uint64_t a0, const void *a1, size_t a2, const void *a3, size_t a4, const void *a5, size_t a6) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; }
void agb_page_zoom(uint64_t a0, float a1) { (void)a0; (void)a1; }
uint64_t agb_page_load(uint64_t a0, uint64_t a1, uint64_t a2, const void *a3, size_t a4, const void *a5, size_t a6) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; return 0; }
void agb_page_held(uint64_t a0, uint64_t a1) { (void)a0; (void)a1; }
uint64_t agb_page_key_test(uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) { (void)a0; (void)a1; (void)a2; (void)a3; return 0; }
void agb_page_under(uint64_t a0, uint64_t a1, float a2, const float *p3, size_t n3) { (void)a0; (void)a1; (void)a2; (void)p3; (void)n3; }
void agb_page_place(uint64_t a0, float a1, float a2, float a3, float a4, float a5, float a6, float a7, uint64_t a8, uint64_t a9) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; (void)a7; (void)a8; (void)a9; }
uint64_t agb_page_reload(uint64_t a0, uint64_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_page_do(uint64_t a0, uint64_t a1) { (void)a0; (void)a1; return 0; }
void agb_page_close(uint64_t a0) { (void)a0; }
uint64_t agb_page_call(uint64_t a0, uint64_t a1, const void *a2, size_t a3, const void *a4, size_t a5, const void *a6, size_t a7, uint64_t a8) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; (void)a7; (void)a8; return 0; }
uint64_t agb_page_called(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_value_test(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_page_read(uint64_t a0, uint64_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_page_run(uint64_t a0, const void *a1, size_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
void agb_page_send(uint64_t a0, const void *a1, size_t a2) { (void)a0; (void)a1; (void)a2; }
uint64_t agb_file_mark(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_file_quarantine(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
void agb_unmarked_test(uint64_t a0) { (void)a0; }
uint64_t agb_file_save(const uint8_t *a0, size_t a1, const uint8_t *a2, size_t a3, uint64_t a4) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; return NV_SAVE_UNWRITTEN; }
uint64_t agb_save_ask(uint64_t a0, uint64_t a1, const void *a2, size_t a3, const void *a4, size_t a5) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; return 0; }
void agb_save_start(uint64_t a0, const void *a1, size_t a2, const void *a3, size_t a4, uint64_t a5) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; }
uint64_t agb_window_shown(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_file_tail(const void *a0, size_t a1, uint64_t a2, uint64_t a3) { (void)a0; (void)a1; (void)a2; (void)a3; return 0; }
uint64_t agb_path_real(const void *a0, size_t a1, uint64_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
uint64_t agb_path_beside(const void *a0, size_t a1, const void *a2, size_t a3, uint64_t a4, uint64_t a5) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; return 0; }
void agb_page_files(uint64_t a0, uint64_t a1, uint64_t a2, float a3, float a4, const void *a5, size_t a6) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; }
uint64_t agb_path_look(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_dir_told(uint64_t a0, const void *a1, size_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
uint64_t agb_path_mark(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
void agb_mount_test(const void *a0, size_t a1) { (void)a0; (void)a1; }
uint64_t agb_path_open(const void *a0, size_t a1, uint64_t a2, uint64_t a3, uint64_t a4) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; return 0; }
uint64_t agb_picture(const void *a0, size_t a1, const void *a2, size_t a3, uint64_t a4, uint64_t a5) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; return 0; }
uint64_t agb_take(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_page_snapshot(uint64_t a0, const void *a1, size_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
uint64_t agb_events(void) { return 0; }
void agb_events_left(void) {}
void agb_drops(uint64_t a0, uint64_t a1, uint64_t a2, const void *a3, size_t a4) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; }
uint64_t agb_drop_test(uint64_t a0, double a1, double a2, uint64_t a3, const void *a4, size_t a5) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; return 0; }
uint64_t agb_drop_picture(void) { return 0; }
void agb_own_clipboard(void) { }
uint64_t agb_clip_test(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_event(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
void agb_menu(const void *a0, size_t a1, uint64_t a2, uint64_t a3, const void *a4, size_t a5) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; }
uint64_t agb_menu_test(const void *a0, size_t a1, const void *a2, size_t a3) { (void)a0; (void)a1; (void)a2; (void)a3; return 0; }
uint64_t agb_menu_read(void) { return 0; }
uint64_t agb_menu_takes(const void *a0, size_t a1, uint64_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
void agb_folder(uint64_t a0, const void *a1, size_t a2, const void *a3, size_t a4, const void *a5, size_t a6) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; }
uint64_t agb_sheet(uint64_t a0) { (void)a0; return 0; }
void agb_open_test(const void *a0, size_t a1) { (void)a0; (void)a1; }
void agb_activate(void) {}
void agb_alert(uint64_t a0, uint64_t a1, const void *a2, size_t a3, const void *a4, size_t a5, const void *a6, size_t a7) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; (void)a7; }
uint64_t agb_welcome(uint64_t a0, const void *a1, size_t a2, const void *a3, size_t a4, const void *a5, size_t a6) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; return 0; }
void agb_reply(uint64_t a0, const void *a1, size_t a2) { (void)a0; (void)a1; (void)a2; }
/// The path behind its links into `out`, which holds `PATH_MAX` bytes. 0 when there is none.
static int real_path(const void *path, size_t len, char *out) {
    char text[PATH_MAX];
    if (len == 0 || len >= sizeof text || memchr(path, 0, len)) return 0;
    memcpy(text, path, len);
    text[len] = 0;
    return realpath(text, out) != NULL;
}

/// As in files.m: another Mac can show the pages of a server.
uint64_t agb_file_check(const void *file, size_t file_len, const void *dir, size_t dir_len) {
    char f[PATH_MAX], d[PATH_MAX], home[PATH_MAX];
    struct stat st;
    if (!real_path(file, file_len, f) || stat(f, &st) != 0 || !S_ISREG(st.st_mode)) return NV_CHECK_FILE;
    if (dir_len == 0) return NV_CHECK_FINE;
    if (!real_path(dir, dir_len, d) || stat(d, &st) != 0 || !S_ISDIR(st.st_mode)) return NV_CHECK_FOLDER;
    const char *own = getenv("HOME");
    if (!strcmp(d, "/") || (own && real_path(own, strlen(own), home) && !strcmp(d, home))) return NV_CHECK_WIDE;
    size_t n = strlen(d);
    return strncmp(f, d, n) == 0 && f[n] == '/' ? NV_CHECK_FINE : NV_CHECK_OUTSIDE;
}
uint64_t agb_picture_load(uint64_t a0, const void *a1, size_t a2, const void *a3, size_t a4, uint64_t a5, const void *a6, size_t a7) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; (void)a7; return 0; }
uint64_t agb_picture_size(const void *a0, size_t a1, uint64_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
uint64_t agb_window_state(uint64_t a0, const void *a1, size_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
uint64_t agb_window_move(uint64_t a0, int64_t a1, int64_t a2, int64_t a3) { (void)a0; (void)a1; (void)a2; (void)a3; return 0; }
uint64_t agb_window_frame(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_window_reframe(uint64_t a0, const void *a1, size_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
uint64_t agb_window_do(uint64_t a0, uint64_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_window_bar(uint64_t a0, uint64_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_window_blur(uint64_t a0, int64_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_browser_clear(void) {  return 0; }
uint64_t agb_browser_clearing(void) {  return 0; }
uint64_t agb_window_key(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_insert(uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, const void *a4, size_t a5) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; return 0; }
uint64_t agb_peer_pid(int32_t a0) { (void)a0; return 0; }
uint64_t agb_child(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_started(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_page_used(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_proc_alive(uint64_t a0, uint64_t a1, uint64_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
uint64_t agb_front(uint64_t a0, const void *a1, size_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
uint64_t agb_front_dirs(uint64_t a0) { (void)a0; return 0; }
void agb_give(const void *a0, size_t a1) { (void)a0; (void)a1; }
uint64_t agb_running(uint64_t a0, uint64_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_build(void) { return 0; }
uint64_t agb_typed_key(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_key_base(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_composed(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
void agb_banners(void) {}
uint64_t agb_notes_allowed(uint64_t a0) { (void)a0; return 0; }
uint64_t agb_note(const void *a0, size_t a1, const void *a2, size_t a3, const void *a4, size_t a5, const void *a6, size_t a7) { (void)a0; (void)a1; (void)a2; (void)a3; (void)a4; (void)a5; (void)a6; (void)a7; return 0; }
void agb_note_drop(const void *a0, size_t a1) { (void)a0; (void)a1; }
void agb_badge(uint64_t a0, uint64_t a1) { (void)a0; (void)a1; }
void agb_bounce(uint64_t a0) { (void)a0; }
void agb_notes_settings(void) {}
void agb_menu_keys(void) {}
void agb_function_keys(void) {}
// Nobody sits at a server, so any sound is fine and none plays.
uint64_t agb_sound(const void *a0, size_t a1, uint64_t a2) { (void)a0; (void)a1; (void)a2; return 1; }
uint64_t agb_still(void) { return 0; }
uint64_t agb_reduced(void) { return 0; }
uint64_t agb_dark(void) { return 1; }
void agb_dark_test(uint64_t a0) { (void)a0; }
uint64_t agb_fonts(void) { return 0; }
uint64_t agb_woken(void) { return 0; }
uint64_t agb_layout(void) { return 0; }
uint64_t agb_layouts(void) { return 0; }
uint64_t agb_layout_pick(const void *a0, size_t a1) { (void)a0; (void)a1; return 0; }
uint64_t agb_layout_moved(void) { return 0; }
uint64_t agb_layout_focus(void) { return 0; }
void agb_own_layouts(void) {}
uint64_t agb_layout_test(uint64_t a0, const void *a1, size_t a2) { (void)a0; (void)a1; (void)a2; return 0; }
