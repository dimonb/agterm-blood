// Windows: which one is which, where they are, their title bars and grounds. Also how the system looks: its appearance, what the
// user asked it for, and its fonts.
#import "agb.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>

static NSMapTable<NSNumber *, NSWindow *> *g_windows;

NSWindow *agb_window(uint64_t win) { return [g_windows objectForKey:@(win)]; }

BOOL agb_holds_keys(NSView *view) {
    NSResponder *first = view.window.firstResponder;
    return [first isKindOfClass:NSView.class] && [(NSView *)first isDescendantOf:view];
}

NSPoint agb_from_top(NSView *view, NSPoint p) { return view.isFlipped ? p : NSMakePoint(p.x, view.bounds.size.height - p.y); }

/// macOS gives a click in the Dock, and `open`, to any running instance of the bundle, a hidden one too, whatever its
/// activation policy. There is nothing to see in that one, so it starts the app that was wanted.
@interface AgbStandIn : NSObject
@end

@implementation AgbStandIn
- (void)reopen:(NSAppleEventDescriptor *)event withReply:(NSAppleEventDescriptor *)reply {
    NSURL *bundle = NSBundle.mainBundle.bundleURL;
    if (![bundle.pathExtension isEqualToString:@"app"]) return;
    // Not by NSWorkspace, which hands on the environment, and with it what makes this one hidden.
    NSDictionary<NSString *, NSString *> *mine = NSProcessInfo.processInfo.environment;
    NSMutableDictionary<NSString *, NSString *> *env = [@{ @"PATH" : @"/usr/bin:/bin:/usr/sbin:/sbin" } mutableCopy];
    for (NSString *name in @[ @"HOME", @"USER", @"LOGNAME", @"SHELL", @"TMPDIR", @"SSH_AUTH_SOCK" ]) env[name] = mine[name];
    NSTask *open = [NSTask new];
    open.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
    open.arguments = @[ @"-n", bundle.path ];
    open.environment = env;
    [open launchAndReturnError:nil];
}
@end

static void stand_in(void) {
    static AgbStandIn *one;
    if (one || !agb_hidden()) return;
    one = [AgbStandIn new];
    [NSAppleEventManager.sharedAppleEventManager setEventHandler:one andSelector:@selector(reopen:withReply:)
                                                   forEventClass:kCoreEventClass andEventID:kAEReopenApplication];
}

/// Ends a hidden instance whose state directory is taken away: the test that started it is over. It saves nothing, for
/// another one may have the same place by now.
void agb_end_with(const uint8_t *dir, size_t dir_len) {
    AGB_POOL;
    static dispatch_source_t gone;
    if (gone || !agb_hidden()) return;
    int fd = open(str(dir, dir_len).fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (fd < 0) return;
    gone = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)fd, DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE,
                                  dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_event_handler(gone, ^{ _exit(0); });
    dispatch_resume(gone);
}

uint64_t agb_claim(const uint8_t *title, size_t title_len, uint64_t win) {
    AGB_POOL;
    stand_in();
    if (!g_windows) g_windows = [NSMapTable strongToWeakObjectsMapTable];
    NSString *want = str(title, title_len);
    for (NSWindow *w in NSApp.windows) {
        if (![w.title isEqualToString:want] || agb_is_window(w)) continue;
        [g_windows setObject:w forKey:@(win)];
        // The app keeps its own state; AppKit would encode the window over and over for nothing.
        w.restorable = NO;
        return 1;
    }
    return 0;
}

/// 1 when any part of the window can be seen, 0 when none, 2 for one that is not known. The first call begins to end the wait for events when that changes.
uint64_t agb_window_seen(uint64_t win) {
    AGB_POOL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        agb_wait_hears(NSNotificationCenter.defaultCenter, NSWindowDidChangeOcclusionStateNotification, nil);
    });
    NSWindow *w = agb_window(win);
    if (!w) return 2;
    return (w.occlusionState & NSWindowOcclusionStateVisible) != 0;
}

/// 1 while the window is on screen, also behind others: not closed, hidden or in the Dock.
uint64_t agb_window_shown(uint64_t win) {
    AGB_POOL;
    return agb_window(win).isVisible;
}

/// Whether it is one that `agb_claim` has found.
BOOL agb_is_window(NSWindow *w) { return [g_windows.objectEnumerator.allObjects containsObject:w]; }

/// The view that takes the terminal's keys, which the keyboard returns to when a page goes.
NSView *agb_shell_view(NSWindow *w) {
    for (NSView *v in w.contentView.subviews) if (v.acceptsFirstResponder && !v.isHidden) return v;
    return w.contentView;
}

void agb_activate(void) {
    AGB_POOL;
    [NSApp unhide:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

/// x, y from the display's top left, width, height, display, zoomed, full screen, minimized.
uint64_t agb_window_state(uint64_t win, int64_t *out, size_t cap) {
    AGB_POOL;
    NSWindow *w = agb_window(win);
    if (!w || cap < 8) return 0;
    NSArray<NSScreen *> *screens = NSScreen.screens;
    NSScreen *s = w.screen ?: screens.firstObject;
    NSRect f = w.frame, d = s.frame;
    out[0] = llround(f.origin.x - d.origin.x);
    out[1] = llround(NSMaxY(d) - NSMaxY(f));
    out[2] = llround(f.size.width);
    out[3] = llround(f.size.height);
    out[4] = s ? (int64_t)[screens indexOfObject:s] : 0;
    out[5] = w.isZoomed;
    out[6] = (w.styleMask & NSWindowStyleMaskFullScreen) != 0;
    out[7] = w.isMiniaturized;
    return 1;
}

/// `display` below 0 keeps the window's own. Returns one of `NV_MOVE_*`.
uint64_t agb_window_move(uint64_t win, int64_t x, int64_t y, int64_t display) {
    AGB_POOL;
    NSWindow *w = agb_window(win);
    if (!w) return NV_MOVE_NO_WINDOW;
    NSArray<NSScreen *> *screens = NSScreen.screens;
    if (display >= (int64_t)screens.count) return NV_MOVE_NO_DISPLAY;
    NSScreen *s = display >= 0 ? screens[display] : (w.screen ?: screens.firstObject);
    if (!s) return NV_MOVE_NO_DISPLAY;
    NSRect v = s.visibleFrame, f = w.frame;
    const CGFloat strip = 80;
    CGFloat left = MIN(MAX(s.frame.origin.x + x, NSMinX(v) - f.size.width + strip), NSMaxX(v) - strip);
    CGFloat top = MIN(MAX(NSMaxY(s.frame) - y, NSMinY(v) + strip), NSMaxY(v));
    [w setFrameTopLeftPoint:NSMakePoint(left, top)];
    return NV_MOVE_DONE;
}

/// AppKit's own text for a window's frame. Nothing for a full-screen window, whose frame is the screen's.
uint64_t agb_window_frame(uint64_t win) {
    AGB_POOL;
    NSWindow *w = agb_window(win);
    BOOL none = !w || (w.styleMask & NSWindowStyleMaskFullScreen);
    return agb_answer(none ? nil : [w.stringWithSavedFrame dataUsingEncoding:NSUTF8StringEncoding]);
}

/// Puts a window where `agb_window_frame` found it. When that display is gone or changed AppKit picks the nearest
/// place, which may have the title bar off the screen, so the limits of a move apply too.
uint64_t agb_window_reframe(uint64_t win, const uint8_t *frame, size_t frame_len) {
    AGB_POOL;
    NSWindow *w = agb_window(win);
    if (!w || frame_len == 0) return 0;
    [w setFrameFromString:str(frame, frame_len)];
    int64_t at[8];
    return agb_window_state(win, at, 8) && agb_window_move(win, at[0], at[1], -1) == NV_MOVE_DONE;
}

/// What System Settings has for a double click on a title bar. The key is missing until the user changes it, and the
/// default is to zoom. "Fill" zooms too, the nearest that a window can be told.
static void title_double(NSWindow *w) {
    if (w.styleMask & NSWindowStyleMaskFullScreen) return;
    NSString *what = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
    if ([what isEqualToString:@"Minimize"]) [w performMiniaturize:nil];
    else if (![what isEqualToString:@"None"]) [w zoom:nil];
}

/// `op` is one of `NV_WIN_*`.
uint64_t agb_window_do(uint64_t win, uint64_t op) {
    AGB_POOL;
    NSWindow *w = agb_window(win);
    if (!w) return 0;
    switch (op) {
        case NV_WIN_ZOOM: [w zoom:nil]; break;
        case NV_WIN_FULL: [w toggleFullScreen:nil]; break;
        case NV_WIN_MINIMIZE: [w miniaturize:nil]; break;
        case NV_WIN_RESTORE: [w deminiaturize:nil]; break;
        case NV_WIN_RAISE: [w makeKeyAndOrderFront:nil]; break;
        case NV_WIN_DOUBLE: title_double(w); break;
        default: return 0;
    }
    return 1;
}

// MARK: - the title bar

/// Something that goes with a window and has to be put right again after full screen.
@interface AgbTied : NSObject
@property(weak) NSWindow *window;
- (void)again:(NSNotification *)note;
@end

@implementation AgbTied
- (void)again:(NSNotification *)note {}
@end

/// The one of a class that goes with a window under `key`. `made` says that there was none yet.
static AgbTied *tied(NSWindow *w, const void *key, Class of, BOOL *made) {
    AgbTied *it = objc_getAssociatedObject(w, key);
    *made = !it;
    if (it) return it;
    it = [of new];
    it.window = w;
    objc_setAssociatedObject(w, key, it, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (NSNotificationName name in @[NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification])
        [NSNotificationCenter.defaultCenter addObserver:it selector:@selector(again:) name:name object:w];
    return it;
}

/// Lies over the terminal's first rows where they are in the title bar's band: there a press moves the window, unless a
/// view says no. It takes no click itself, so they reach the terminal.
@interface AgbStill : NSView
@end

@implementation AgbStill
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
/// What AppKit asks a view under the title bar. It is not in the headers; browsers' views answer it for the same reason.
- (NSRect)_opaqueRectForWindowMoveWhenInTitlebar { return self.bounds; }
@end

/// How much of the top edge still moves a window without a title bar.
static const CGFloat kBarStrip = 3;

/// A window's title bar, put right again after full screen, for which AppKit and the library set up their own.
@interface AgbBar : AgbTied
@property uint64_t mode;
@property(strong) NSToolbar *toolbar;
@property(strong) AgbStill *still;
@end

@implementation AgbBar
- (void)again:(NSNotification *)note {
    // The library puts its toolbar back in the same notification, maybe after this.
    dispatch_async(dispatch_get_main_queue(), ^{ [self apply]; });
}

- (void)put:(NSToolbar *)toolbar {
    NSWindow *w = self.window;
    NSRect f = w.frame;
    w.toolbar = toolbar;
    if (!NSEqualRects(w.frame, f)) [w setFrame:f display:NO];
}

- (void)apply {
    NSWindow *w = self.window;
    if (!w) return;
    BOOL full = (w.styleMask & NSWindowStyleMaskFullScreen) != 0;
    if (!full && self.mode != NV_BAR_NORMAL && w.toolbar) {
        self.toolbar = w.toolbar;
        [self put:nil];
    } else if (!full && self.mode == NV_BAR_NORMAL && !w.toolbar && self.toolbar) {
        [self put:self.toolbar];
    }
    BOOL bare = self.mode == NV_BAR_HIDDEN && !full;
    for (NSNumber *b in @[@(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton)])
        [w standardWindowButton:b.unsignedIntegerValue].hidden = bare;
    // Its material would lie over the terminal, where the app draws no bar.
    for (NSView *c in w.contentView.superview.subviews)
        if ([NSStringFromClass(c.class) isEqualToString:@"NSTitlebarContainerView"])
            for (NSView *v in c.subviews)
                if ([NSStringFromClass(v.class) isEqualToString:@"_NSTitlebarDecorationView"]) v.hidden = bare;
    [self.still removeFromSuperview];
    self.still = nil;
    CGFloat band = NSHeight(w.frame) - NSMaxY(w.contentLayoutRect);
    if (!bare || band <= kBarStrip) return;
    NSRect b = w.contentView.bounds;
    self.still = [[AgbStill alloc] initWithFrame:NSMakeRect(0, NSMaxY(b) - band, NSWidth(b), band - kBarStrip)];
    self.still.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [w.contentView addSubview:self.still];
}
@end

/// `mode` is one of `NV_BAR_*`: that of a window with a toolbar, the lower one without, or that one with no buttons. 0 no such window.
uint64_t agb_window_bar(uint64_t win, uint64_t mode) {
    AGB_POOL;
    static const char key;
    NSWindow *w = agb_window(win);
    if (!w) return 0;
    BOOL made;
    AgbBar *bar = (AgbBar *)tied(w, &key, AgbBar.class, &made);
    bar.mode = mode;
    [bar apply];
    return 1;
}

/// A window that shows the desktop without a material, and how it was before.
@interface AgbSheer : AgbTied
@property int64_t blur;
@property BOOL opaque;
@property(strong) NSColor *color;
@end

@implementation AgbSheer
- (void)again:(NSNotification *)note { [self apply]; }

- (void)apply {
    NSWindow *w = self.window;
    if (!w) return;
    BOOL on = self.blur >= 0 && !(w.styleMask & NSWindowStyleMaskFullScreen);
    w.opaque = on ? NO : self.opaque;
    w.backgroundColor = on ? NSColor.clearColor : self.color;
    // The private call that terminals blur with, Terminal and Ghostty too. Without it the desktop shows sharp.
    int (*connection)(void) = (int (*)(void))dlsym(RTLD_DEFAULT, "CGSDefaultConnectionForThread");
    int (*radius)(int, NSInteger, int) = (int (*)(int, NSInteger, int))dlsym(RTLD_DEFAULT, "CGSSetWindowBackgroundBlurRadius");
    if (connection && radius) radius(connection(), w.windowNumber, on ? (int)self.blur : 0);
    [w invalidateShadow];
}
@end

/// `blur`: how much the desktop is blurred, below 0 for a window as the library made it. 0 no such window.
uint64_t agb_window_blur(uint64_t win, int64_t blur) {
    AGB_POOL;
    static const char key;
    NSWindow *w = agb_window(win);
    if (!w || w.windowNumber <= 0) return 0;
    BOOL made;
    AgbSheer *sheer = (AgbSheer *)tied(w, &key, AgbSheer.class, &made);
    if (made) {
        sheer.opaque = w.opaque;
        sheer.color = w.backgroundColor;
    }
    sheer.blur = MIN(blur, 100);
    [sheer apply];
    return 1;
}

// MARK: - how the system looks

/// 1 when the user asked macOS for less transparency. The app asks at every turn, so it is read anew only on a change.
uint64_t agb_reduced(void) {
    AGB_POOL;
    static dispatch_once_t once;
    static BOOL reduced;
    dispatch_once(&once, ^{
        NSWorkspace *space = NSWorkspace.sharedWorkspace;
        reduced = space.accessibilityDisplayShouldReduceTransparency;
        agb_wait_hears(space.notificationCenter, NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification,
                       ^{ reduced = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency; });
    });
    return reduced;
}

static BOOL g_dark = YES;

@interface AgbLook : NSObject
@end
@implementation AgbLook
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)app change:(NSDictionary *)change context:(void *)ctx {
    (void)path; (void)app; (void)change; (void)ctx;
    [self read];
    agb_end_wait();
}
- (void)read {
    NSString *best = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    g_dark = [best isEqualToString:NSAppearanceNameDarkAqua];
}
@end

/// 1 while the system's appearance is dark: only the windows have an appearance of their own here, never the app. Asked at
/// every turn, read anew on a change.
uint64_t agb_dark(void) {
    AGB_POOL;
    static dispatch_once_t once;
    static AgbLook *look;
    dispatch_once(&once, ^{
        look = [AgbLook new];
        [NSApplication.sharedApplication addObserver:look forKeyPath:@"effectiveAppearance" options:0 context:NULL];
        [look read];
    });
    return g_dark;
}

void agb_dark_test(uint64_t want) {
    AGB_POOL;
    NSApp.appearance = want ? [NSAppearance appearanceNamed:want == NV_DARK_LIGHT ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua] : nil;
}

/// The installed font families whose regular face has letters of one width, by name, one to a line. Reading the traits of
/// a descriptor loads no font.
uint64_t agb_fonts(void) {
    AGB_POOL;
    static NSData *list;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:NSFontSetChangedNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *n) { (void)n; list = nil; }];
    });
    if (!list) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (NSString *family in NSFontManager.sharedFontManager.availableFontFamilies) {
            CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)@{(id)kCTFontFamilyNameAttribute : family});
            NSDictionary *traits = CFBridgingRelease(CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute));
            CFRelease(d);
            BOOL odd = [family rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound;
            if (!odd && ([traits[(id)kCTFontSymbolicTrait] unsignedIntValue] & kCTFontTraitMonoSpace)) [names addObject:family];
        }
        [names sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        list = [[names componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    }
    return agb_answer(list);
}

uint64_t agb_still(void) {
    AGB_POOL;
    return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}
