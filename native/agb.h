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
    NV_REVIEW = 16384,
    NV_FILES = 32768,
    NV_TAB = 65536,
};

/// What `agb_page_switch` shows of the switch between a file and its changes.
enum : uint64_t {
    NV_SWITCH_NONE = 0,
    NV_SWITCH_OFF = 1,
    NV_SWITCH_ON = 2,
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

/// What `agb_insert` presses once the text is in the field.
enum : uint64_t {
    NV_SUBMIT_NONE = 0,
    NV_SUBMIT_RETURN = 1,
    NV_SUBMIT_REVIEW = 2,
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

/// What is at a path in the folder of a Files page, or why it is not read, see `folder.c`.
enum {
    NV_IN_NOTHING = 0,
    NV_IN_FILE = 1,
    NV_IN_FOLDER = 2,
    NV_IN_LINK = 3,
    NV_IN_OTHER = 4,
    NV_IN_OUTSIDE = 5,
    NV_IN_UNREAD = 6,
    NV_IN_LARGE = 7,
    NV_IN_ROOM = 8,
};

/// What `agb_host_kind` says of a host.
enum : uint64_t {
    NV_HOST_NEAR = 1,
    NV_HOST_LOOPBACK = 2,
};

/// What `agb_picture_load` makes a picture of.
enum : uint64_t {
    NV_PIC_FILE = 0,
    NV_PIC_TEXT = 1,
};

/// What an area of `agb_drops` takes.
enum : uint64_t {
    NV_DROP_NONE = 0,
    NV_DROP_ANY = 1,
    NV_DROP_FOLDERS = 2,
};

/// What `agb_notes_allowed` says.
enum : uint64_t {
    NV_NOTES_UNASKED = 0,
    NV_NOTES_ALLOWED = 1,
    NV_NOTES_REFUSED = 2,
};

/// Where the removal of `agb_browser_clear` is.
enum : uint64_t {
    NV_CLEAR_IDLE = 0,
    NV_CLEAR_BUSY = 1,
    NV_CLEAR_DONE = 2,
};

/// The appearance that `agb_dark_test` gives.
enum : uint64_t {
    NV_DARK_SYSTEM = 0,
    NV_DARK_LIGHT = 1,
    NV_DARK_DARK = 2,
};

/// What `agb_file_check` finds wrong with a file to show or with the folder it may read from: the file is none, the folder
/// is none, the folder is / or the home folder, the file is outside of it.
enum : uint64_t {
    NV_CHECK_FINE = 0,
    NV_CHECK_FILE = 1,
    NV_CHECK_FOLDER = 2,
    NV_CHECK_WIDE = 3,
    NV_CHECK_OUTSIDE = 4,
};

/// What came of `agb_window_move`.
enum : uint64_t {
    NV_MOVE_NO_WINDOW = 0,
    NV_MOVE_DONE = 1,
    NV_MOVE_NO_DISPLAY = 2,
};

/// What came of `agb_file_save`: there is no room, the file cannot be written there, another one has come there since the user
/// chose the place, or it cannot be marked as downloaded.
enum : uint64_t {
    NV_SAVE_DONE = 0,
    NV_SAVE_FULL = 1,
    NV_SAVE_UNWRITTEN = 2,
    NV_SAVE_TAKEN = 3,
    NV_SAVE_UNMARKED = 4,
};

/// The most bytes that a page of another Mac may ask at once.
enum : uint64_t {
    NV_MOST_ASKED = 65536,
};

/// The limits of `agterm.expose`, see `src/page_calls.blood`: the calls of a page that wait at once, the bytes of an answer and how
/// deep it may lie, the methods that a page offers and the bytes of the name of one.
enum : uint64_t {
    NV_MOST_CALLS = 64,
    NV_MOST_ANSWER = 1048576,
    NV_MOST_DEPTH = 126,
    NV_MOST_METHODS = 256,
    NV_MOST_NAME = 200,
};

/// The limits of `agterm.emit`, see `src/page_emit.blood`: the bytes of the name and the data of an event together, how many a page may
/// send in a bunch, and how many in a second after that.
enum : uint64_t {
    NV_MOST_EVENT = 16384,
    NV_EVENT_BUNCH = 40,
    NV_EVENT_RATE = 10,
};

uint64_t agb_host_kind(const uint8_t *host, size_t len);
uint64_t agb_file_save(const uint8_t *from, size_t from_len, const uint8_t *to, size_t to_len, uint64_t replaces);

/// Whether this is a test run without a visible window, which has to leave alone what is the user's. In posix.c.
uint64_t agb_hidden(void);

// The rest is for `native/*.m` alone: what more than one of them needs. A name that the linker sees begins with
// `agb_`, as those that Blood calls, since the libraries of the app are in one program with them.
#ifdef __OBJC__
#import <Foundation/Foundation.h>

@class NSColor, NSEvent, NSPasteboard, NSView, NSWindow, WKContentWorld, WKScriptMessage, WKUserContentController, WKWebView;

/// Puts an event in the queue of the window library.
extern uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b);
/// Kinds of its events: a key that went down, and a change of the keys held with others.
enum : uint64_t {
    AGB_EV_KEY = 7,
    AGB_EV_HELD = 14,
};

void *objc_autoreleasePoolPush(void);
void objc_autoreleasePoolPop(void *pool);
static inline void agb_pool_end(void **pool) { objc_autoreleasePoolPop(*pool); }
/// First in a function that Blood calls and that touches a page or another large object: an `@autoreleasepool` to its end.
/// Blood's loop has none, so what a getter such as `p.web` hands out there would live as long as the app, and a web view
/// keeps a process of its own.
#define AGB_POOL __attribute__((cleanup(agb_pool_end), unused)) void *agb_pool = objc_autoreleasePoolPush()

/// A text of Blood's; an empty one when it is not UTF-8.
static inline NSString *str(const uint8_t *p, size_t n) {
    if (!p || n == 0) return @"";
    return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"";
}

// events.m
uint64_t agb_answer(NSData *data);
NSData *agb_take_answer(void);
NSData *agb_left_answer(void);
void agb_post(uint64_t host, uint64_t wake, NSDictionary *event);
void agb_end_wait(void);
/// From now on the notification `name` ends the wait for events, after `then`, which may be nil.
void agb_wait_hears(NSNotificationCenter *center, NSNotificationName name, void (^then)(void));
/// Lets the run loop go on until `done`, at most for `seconds`. Returns `done`.
BOOL agb_spin(BOOL *done, NSTimeInterval seconds);

// keys.m
/// What can be held with a key, in the window library's own bits.
enum : uint64_t {
    AGB_COMMAND = 1,
    AGB_SHIFT = 2,
    AGB_OPTION = 4,
    AGB_CONTROL = 8,
    /// The key itself is held.
    AGB_REPEAT = 16,
};
uint64_t agb_held(NSEvent *event);
/// Gives the window library a press of a key that did not come to it, as `event` had it.
void agb_press(uint64_t host, uint64_t held, int64_t key, NSEvent *event);

// insert.m
/// Lets the pages of `ucc` keep track of an input method that composes, which WebKit does not tell `agb_insert`.
void agb_insert_track(WKUserContentController *ucc);

// files.m
NSString *agb_picture_kind(NSData *d);
BOOL agb_is_pdf(NSData *d);

// proc.m
NSArray<NSString *> *agb_dirs_of(uint64_t shell);

// pictures.m
/// The color of `#rrggbb`, `fallback` for any other text.
NSColor *agb_color(NSString *hex, NSColor *fallback);

// windows.m
/// The window that the app knows as `win`, or nil.
NSWindow *agb_window(uint64_t win);
BOOL agb_is_window(NSWindow *w);
NSView *agb_shell_view(NSWindow *w);
/// Whether the view or one in it has the keyboard of its window.
BOOL agb_holds_keys(NSView *view);
/// A point of a view, counted from its top. The same turns such a point back into one of the view's own.
NSPoint agb_from_top(NSView *view, NSPoint p);

// drops.m
BOOL agb_has_promises(NSPasteboard *board);
BOOL agb_has_files(NSPasteboard *board);
NSArray<NSURL *> *agb_files_on(NSPasteboard *board);
NSArray<NSString *> *agb_dragged_types(void);
NSData *agb_dragged_picture(NSPasteboard *board, BOOL *large);
/// Keeps a picture for `agb_drop_picture`.
void agb_keep_picture(NSData *picture);
/// The window of the library's that the events of a view are for, 0 for a view that draws no terminals.
uint64_t agb_drops_host(NSView *view);

// calls.m
/// Whether what a page with these flags offers can be called.
BOOL agb_calls_taken(uint64_t flags);
/// Whether it may send events: such a page, or one that another Mac opened over a session and this one shows.
BOOL agb_calls_heard(uint64_t flags);
/// The object, as a script, with what such a page has in `window.agterm` beside `request`.
NSString *agb_calls_script(uint64_t flags);
/// `text` with a mark in place of each half of a pair of surrogates: an event that has one is lost.
NSString *agb_whole(NSString *text);
/// What a page says it offers, as the event for the app. nil when it is refused, and `why`.
NSDictionary *agb_calls_offer(WKScriptMessage *m, NSString **why);
/// Whether a message of the page is an event of `agterm.emit`.
BOOL agb_calls_emits(WKScriptMessage *m);
/// What a page emits, as the event for the app. nil when it is refused, and `why`.
NSDictionary *agb_calls_emit(WKScriptMessage *m, NSString **why);

// pages.m
WKWebView *agb_page_web(uint64_t ident);
/// Tells the app something about a page. NO when the page is closed.
BOOL agb_page_tell(uint64_t ident, NSString *kind, NSDictionary *more);
WKWebView *agb_page_over(NSWindow *w, NSPoint at);
/// Runs a script in a page's main frame and waits up to 5 seconds for what it returns. nil when it failed, or when it was `late`,
/// which may be NULL.
id agb_page_ask(WKWebView *web, NSString *js, NSDictionary *args, WKContentWorld *world, BOOL *late);
#endif
