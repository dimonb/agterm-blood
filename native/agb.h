// The numbers that stand for kinds on both sides. `src/native.blood` has the same names with the same values, and a test
// compares the two files: a number goes into both.
#pragma once
#include <stddef.h>
#include <stdint.h>

/// What a page is and may do, bits of `flags` in `agb_page_open`.
enum : uint64_t {
    NV_SCRIPT = 1,
    NV_NAVIGATION = 2,
    NV_CHROMELESS = 4,
    NV_BROWSE = 8,
    NV_PERSISTENT = 16,
    NV_BRIDGE = 32,
    NV_ROW = 64,
    NV_PANEL = 128,
    NV_VIEWER = 256,
    NV_ESC = 512,
    NV_FAR = 1024,
    NV_AWAY = 2048,
    NV_ACCEPT = 4096,
    NV_DROPS = 8192,
};

/// What `agb_page_load` loads.
enum : uint64_t {
    NV_LOAD_TEXT = 0,
    NV_LOAD_FILE = 1,
    NV_LOAD_WEB = 2,
    NV_LOAD_SEALED = 3,
    NV_LOAD_READ = 4,
    NV_LOAD_NOTE = 5,
};

/// What `agb_page_do` does.
enum : uint64_t {
    NV_DO_BACK = 1,
    NV_DO_FORWARD = 2,
    NV_DO_BROWSER = 3,
    NV_DO_FINDER = 4,
    NV_DO_KEYS = 5,
};

/// Whether `agb_page_place` moves the keyboard.
enum : uint64_t {
    NV_KEYS_STAY = 0,
    NV_KEYS_GIVE = 1,
    NV_KEYS_TAKE = 2,
};

/// What `agb_window_do` does.
enum : uint64_t {
    NV_WIN_ZOOM = 0,
    NV_WIN_FULL = 1,
    NV_WIN_MINIMIZE = 2,
    NV_WIN_RESTORE = 3,
    NV_WIN_RAISE = 4,
    NV_WIN_DOUBLE = 5,
};

/// The title bars of `agb_window_bar`.
enum : uint64_t {
    NV_BAR_NORMAL = 0,
    NV_BAR_COMPACT = 1,
    NV_BAR_HIDDEN = 2,
};

/// How `agb_path_open` looks at a file.
enum : uint64_t {
    NV_FORM_TEXT = 0,
    NV_FORM_PICTURE = 1,
    NV_FORM_PDF = 2,
    NV_FORM_LOG = 3,
    NV_FORM_ANY = 4,
};

/// What is at a path, or why it is not read. `LI_CLIPPED` comes on top of `LI_FILE`.
enum {
    LI_MISSING = 0,
    LI_FILE = 1,
    LI_FOLDER = 2,
    LI_OTHER = 3,
    LI_BARRED = 4,
    LI_AWAY = 5,
    LI_LARGE = 6,
    LI_FALSE = 7,
    LI_OUTSIDE = 8,
    LI_CLIPPED = 128,
};

/// What `agb_host_kind` says of a host.
enum : uint64_t {
    NV_HOST_NEAR = 1,
    NV_HOST_LOOPBACK = 2,
};

/// The most bytes that a page of another Mac may ask at once.
enum : uint64_t {
    NV_MOST_ASKED = 65536,
};

uint64_t agb_host_kind(const uint8_t *host, size_t len);
