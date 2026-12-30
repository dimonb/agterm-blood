// The parts of AppKit that Blood's window library has no call for: web pages over a session, and window
// placement. Everything runs on the UI thread. What happens later comes back
// through one event queue, read by `agb_event`. A call that answers with bytes at once leaves them by `agb_answer`.
#include <sys/stat.h>
#import <QuartzCore/QuartzCore.h>
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <Carbon/Carbon.h>
#import <Network/Network.h>
#import <UserNotifications/UserNotifications.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#include <arpa/inet.h>
#include <stdatomic.h>
#include <signal.h>
#include <fcntl.h>
#include <sys/mount.h>
#include <sys/resource.h>

extern uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b);

/// Change it with `OV_STRIP_PT` in sizes.blood.
static const CGFloat kStripHeight = 28;
static NSMutableArray<NSData *> *g_events;
static NSMapTable<NSNumber *, NSWindow *> *g_windows;
static NSMutableDictionary<NSNumber *, id> *g_pages;
static NSMutableDictionary<NSNumber *, void (^)(id, NSString *)> *g_replies;
static uint64_t g_next_reply = 1;

static NSString *str(const uint8_t *p, size_t n) {
    if (!p || n == 0) return @"";
    return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"";
}

/// What the last call that answers with bytes left. A plain pointer, as ARC keeps none for each thread: the app makes all
/// these calls on its UI thread, but tests run on several.
static _Thread_local CFDataRef t_answer;

/// Leaves `data` for `agb_take` in place of what was there, nil for nothing. Returns its size.
uint64_t agb_answer(NSData *data) {
    if (t_answer) CFRelease(t_answer);
    t_answer = data.length ? CFBridgingRetain(data) : NULL;
    return data.length;
}

/// The answer, which is then gone from there. nil without one.
static NSData *take_answer(void) {
    NSData *data = CFBridgingRelease(t_answer);
    t_answer = NULL;
    return data;
}

static size_t copy_out(NSData *data, uint8_t *out, size_t cap) {
    if (data.length && data.length <= cap) memcpy(out, data.bytes, data.length);
    return data.length;
}

/// Hands the answer over and returns its size. It is gone afterwards, also when it did not fit and nothing was copied.
uint64_t agb_take(uint8_t *out, size_t cap) { return copy_out(take_answer(), out, cap); }

static NSString *css_color(NSString *hex) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^#[0-9a-fA-F]{6}$" options:0 error:nil];
    return [re numberOfMatchesInString:hex options:0 range:NSMakeRange(0, hex.length)] == 1 ? hex : nil;
}

static NSColor *ns_color(NSString *hex, NSColor *fallback) {
    if (!css_color(hex)) return fallback;
    unsigned v = 0;
    [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&v];
    return [NSColor colorWithSRGBRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
}

// MARK: - waking

static _Atomic uint64_t g_woken;

/// 1 when the display woke or the network came or changed since the last call. The first call starts the watch.
uint64_t agb_woken(void) {
    static dispatch_once_t once;
    static nw_path_monitor_t monitor;
    dispatch_once(&once, ^{
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceScreensDidWakeNotification object:nil queue:nil
                                                                usingBlock:^(NSNotification *n) { (void)n; g_woken = 1; }];
        monitor = nw_path_monitor_create();
        nw_path_monitor_set_queue(monitor, dispatch_queue_create("agterm-blood.network", DISPATCH_QUEUE_SERIAL));
        __block BOOL first = YES;
        nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
            // The first report says how the network is, not that it changed.
            if (!first && nw_path_get_status(path) == nw_path_status_satisfied) g_woken = 1;
            first = NO;
        });
        nw_path_monitor_start(monitor);
    });
    return atomic_exchange(&g_woken, 0);
}

// MARK: - leaving

// MARK: - keyboard

/// The key that types `scalar` in `layout`, with Shift or without: its virtual code plus one, 0 for none.
static uint64_t key_typing(const UCKeyboardLayout *layout, uint32_t scalar) {
    static const UInt32 kShift = shiftKey >> 8;
    for (UInt16 vk = 0; vk <= kVK_ANSI_Grave; vk++) {
        for (int shifted = 0; shifted < 2; shifted++) {
            UInt32 dead = 0;
            UniChar out[4];
            UniCharCount n = 0;
            OSStatus err = UCKeyTranslate(layout, vk, kUCKeyActionDown, shifted ? kShift : 0, LMGetKbdType(),
                                          kUCKeyTranslateNoDeadKeysMask, &dead, 4, &n, out);
            if (err == noErr && n == 1 && out[0] == scalar) return vk + 1u;
        }
    }
    return 0;
}

/// `key_typing` in the layout in use now.
uint64_t agb_typed_key(uint64_t scalar) {
    TISInputSourceRef source = TISCopyCurrentKeyboardLayoutInputSource();
    if (!source) return 0;
    CFDataRef data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData);
    uint64_t key = data ? key_typing((const UCKeyboardLayout *)CFDataGetBytePtr(data), (uint32_t)scalar) : 0;
    CFRelease(source);
    return key;
}

/// The text in Unicode's form NFC.
uint64_t agb_composed(const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding];
        return agb_answer([s.precomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding]);
    }
}

/// What the key types in the layout in use now with nothing held, 0 for a key that types nothing alone.
uint64_t agb_key_base(uint64_t vk) {
    TISInputSourceRef source = TISCopyCurrentKeyboardLayoutInputSource();
    if (!source) return 0;
    CFDataRef data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData);
    UInt32 dead = 0;
    UniChar out[4];
    UniCharCount n = 0;
    OSStatus err = data ? UCKeyTranslate((const UCKeyboardLayout *)CFDataGetBytePtr(data), (UInt16)vk, kUCKeyActionDown, 0, LMGetKbdType(),
                                         kUCKeyTranslateNoDeadKeysMask, &dead, 4, &n, out) : 1;
    CFRelease(source);
    return err == noErr && n == 1 ? out[0] : 0;
}

static void end_wait(void);
static BOOL hidden_run(void);

/// Made-up layouts of a test run, in place of the user's. macOS has one layout for all apps, so a test may not touch it.
static NSDictionary<NSString *, NSString *> *g_own_layouts;
static NSString *g_own_layout;
static BOOL g_own_focus;
static BOOL g_layout_moved;

static void layout_moved(void) {
    g_layout_moved = YES;
    end_wait();
}

void agb_own_layouts(void) {
    if (g_own_layouts) return;
    g_own_layout = @"com.apple.keylayout.Russian";
    g_own_layouts = @{@"com.apple.keylayout.US" : @"U.S.", @"com.apple.keylayout.Russian" : @"Russian", @"com.apple.keylayout.German" : @"German"};
}

uint64_t agb_layout_test(uint64_t focus, const uint8_t *ident, size_t len) {
    if (!g_own_layouts) return 0;
    g_own_focus = focus != 0;
    if (len) g_own_layout = str(ident, len);
    layout_moved();
    return 1;
}

static NSString *source_text(TISInputSourceRef source, CFStringRef key) {
    CFStringRef text = TISGetInputSourceProperty(source, key);
    return text ? [(__bridge NSString *)text copy] : nil;
}

/// The keyboard layouts and input methods that are turned on and that a program may select.
static NSArray *layout_sources(void) {
    NSDictionary *filter = @{(__bridge id)kTISPropertyInputSourceCategory : (__bridge id)kTISCategoryKeyboardInputSource,
                             (__bridge id)kTISPropertyInputSourceIsSelectCapable : @YES};
    return CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)filter, false)) ?: @[];
}

uint64_t agb_layout(void) {
    NSString *ident = g_own_layout;
    if (!g_own_layouts) {
        if (hidden_run()) return agb_answer(nil);
        TISInputSourceRef source = TISCopyCurrentKeyboardInputSource();
        if (!source) return agb_answer(nil);
        ident = source_text(source, kTISPropertyInputSourceID);
        CFRelease(source);
    }
    return agb_answer([ident dataUsingEncoding:NSUTF8StringEncoding]);
}

uint64_t agb_layouts(void) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (g_own_layouts) {
        for (NSString *ident in [g_own_layouts.allKeys sortedArrayUsingSelector:@selector(compare:)])
            [lines addObject:[NSString stringWithFormat:@"%@\t%@", ident, g_own_layouts[ident]]];
    } else if (!hidden_run()) {
        for (id one in layout_sources()) {
            TISInputSourceRef source = (__bridge TISInputSourceRef)one;
            NSString *ident = source_text(source, kTISPropertyInputSourceID);
            if (ident) [lines addObject:[NSString stringWithFormat:@"%@\t%@", ident, source_text(source, kTISPropertyLocalizedName) ?: ident]];
        }
    }
    return agb_answer([[lines componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]);
}

uint64_t agb_layout_pick(const uint8_t *ident, size_t len) {
    NSString *want = str(ident, len);
    if (g_own_layouts) {
        if (!g_own_layouts[want]) return 0;
        g_own_layout = want;
        return 1;
    }
    if (hidden_run()) return 0;
    for (id one in layout_sources()) {
        TISInputSourceRef source = (__bridge TISInputSourceRef)one;
        if ([source_text(source, kTISPropertyInputSourceID) isEqualToString:want]) return TISSelectInputSource(source) == noErr;
    }
    return 0;
}

uint64_t agb_layout_moved(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_layout_moved = YES;
        if (g_own_layouts || hidden_run()) return;
        void (^heard)(NSNotification *) = ^(NSNotification *n) { (void)n; layout_moved(); };
        // Those of the app too: a window can stay the key window after the app is no longer in front.
        for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
                                          NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification])
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:heard];
        for (NSString *name in @[(__bridge NSString *)kTISNotifySelectedKeyboardInputSourceChanged,
                                 (__bridge NSString *)kTISNotifyEnabledKeyboardInputSourcesChanged])
            [NSDistributedNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:heard];
    });
    BOOL moved = g_layout_moved;
    g_layout_moved = NO;
    return moved;
}

uint64_t agb_layout_focus(void) {
    if (g_own_layouts) return g_own_focus;
    if (!NSApp.isActive) return 0;
    for (NSWindow *w in NSApp.windows) if (w.isKeyWindow) return 1;
    return 0;
}

// MARK: - pages

typedef NS_OPTIONS(uint64_t, AgbFlags) {
    AgbScript = 1, AgbNavigation = 2, AgbChromeless = 4, AgbBrowse = 8, AgbPersistent = 16, AgbBridge = 32,
    AgbRow = 64, AgbPanel = 128, AgbViewer = 256, AgbEsc = 512, AgbFar = 1024, AgbAway = 2048, AgbAccept = 4096, AgbDropsOn = 8192,
};

void agb_insert_track(WKUserContentController *ucc);

uint64_t agb_page_do(uint64_t ident, uint64_t op);

static BOOL hidden_run(void) {
    const char *hidden = getenv("AGTERM_BLOOD_HIDDEN");
    return hidden && strcmp(hidden, "1") == 0;
}

/// Where persistent pages keep their logins. A hidden test run has its own, so it cannot touch the user's.
static WKWebsiteDataStore *saved_store(void) {
    if (!hidden_run()) return WKWebsiteDataStore.defaultDataStore;
    return [WKWebsiteDataStore dataStoreForIdentifier:[[NSUUID alloc] initWithUUIDString:@"A67E0B10-0D00-4000-8000-7E5700000001"]];
}

/// Runs in a world of its own, so tagged buttons work with the page's JavaScript off.
static NSString *const kTagScript = @"(()=>{"
    "const send=(el,extra)=>{let args={};try{args=JSON.parse(el.getAttribute('data-agterm-args')||'{}')}catch(e){return}"
    "for(const k of Object.keys(extra)){if(k in args)return;args[k]=extra[k]}"
    "const m={cmd:el.getAttribute('data-agterm'),args};const t=el.getAttribute('data-agterm-target');if(t)m.target=t;"
    "const into=el.getAttribute('data-agterm-into');const show=s=>{if(!into)return;const o=document.querySelector(into);if(o)o.textContent=s};"
    "webkit.messageHandlers.agterm.postMessage(m).then(r=>show(JSON.stringify(r,null,2)),e=>show(String(e.message||e)))};"
    "addEventListener('click',e=>{if(!e.isTrusted)return;const b=e.target.closest&&e.target.closest('[data-agterm]');"
    "if(!b||b.tagName==='FORM')return;e.preventDefault();send(b,{})},true);"
    "addEventListener('submit',e=>{const f=e.target;if(!f.hasAttribute('data-agterm'))return;e.preventDefault();const x={};"
    "for(const i of f.elements){if(!i.name||i.disabled)continue;if(i.type==='radio'&&!i.checked)continue;if(i.name in x)return;"
    "x[i.name]=i.type==='checkbox'?i.checked:i.type==='number'?i.valueAsNumber:i.value}send(f,x)},true)})()";

static NSString *const kRequestScript = @"Object.defineProperty(window,'agterm',{value:Object.freeze({"
    "request:(cmd,o={})=>webkit.messageHandlers.agterm.postMessage({cmd,target:o.target,args:o.args||{}})})})";

/// Hands files to a page opened with `--accept-files`, whose script hears of them as an event. The page keeps a request open
/// for the next ones: a script run in the page for it would count as a press of the user there. As in agterm: the first
/// request comes when the document's own scripts have run, and one from before the page was left does not count.
static NSString *const kFilesScript = @"(()=>{const h=webkit.messageHandlers.agtermFiles;let loop=0;"
    "const arm=()=>{const mine=++loop;h.postMessage(null).then(files=>{if(mine!==loop)return;"
    "dispatchEvent(new CustomEvent('agterm:files',{detail:files}));arm()},"
    "e=>{if(mine===loop&&e.message==='document changed')arm()})};"
    "addEventListener('pagehide',()=>{loop++});addEventListener('pageshow',e=>{if(e.persisted)arm()});"
    "addEventListener('DOMContentLoaded',arm,{once:true,capture:true})})()";

@interface WKWebView (AgbPrivate)
- (void)_setShouldSuppressFirstResponderChanges:(BOOL)on;
- (void)_setIgnoresMouseMoveEvents:(BOOL)on;
- (void)paste:(id)sender;
- (void)pasteAsPlainText:(id)sender;
- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)board;
@end

@interface WKNavigationAction (AgbPrivate)
/// Whether it came of a key, a click or the like of the user, also when a script or a redirect was in between.
@property(nonatomic, readonly) BOOL _isUserInitiated;
@end

static BOOL has_promises(NSPasteboard *board) {
    for (NSString *type in NSFilePromiseReceiver.readableDraggedTypes) if ([board.types containsObject:type]) return YES;
    return NO;
}

/// The picture of the last drop. An event tells of it, so other answers can come before it is asked for.
static NSData *g_dropped;
static NSData *dragged_picture(NSPasteboard *board, BOOL *large);

static NSArray<NSURL *> *files_on(NSPasteboard *board) {
    return [board readObjectsForClasses:@[ NSURL.class ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }] ?: @[];
}

static BOOL has_files(NSPasteboard *board) {
    return [board canReadObjectForClasses:@[ NSURL.class ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }];
}

@class AgbWebView;

/// Stands in for WebKit's own Paste in the menu of a page, which does not go by `paste:`.
@interface AgbMenuPaste : NSObject <NSMenuItemValidation>
@property(nonatomic, weak) AgbWebView *web;
@property(nonatomic, strong) id target;
@property(nonatomic) SEL action;
@end

@interface AgbWebView : WKWebView
/// Gets the files and pictures that are dropped or pasted on a page that takes them, `at` where they fell, and says whether it
/// has a use for them. None on any other page.
@property(nonatomic, copy) BOOL (^onFiles)(NSPasteboard *board, BOOL drop, NSPoint at);
/// Files dragged over the page are the page's own affair, as in a browser.
@property(nonatomic) BOOL leavesDrops;
@property(nonatomic) BOOL draggedIn;
@property(nonatomic, strong) AgbMenuPaste *menuPaste;
@property(nonatomic, weak) NSView *shell;
@property(nonatomic) BOOL quiet;
@property(nonatomic, copy) void (^onCancel)(void);
// The page has a use for Esc, and so for Command and a period.
@property(nonatomic) BOOL cancels;
@property(nonatomic) uint64_t host;
/// Called when the page gets the keyboard other than from the app.
@property(nonatomic, copy) void (^onFocus)(void);
@property(nonatomic) BOOL placing;
/// The user said no to opening a link; the page may ask again once they press something in it.
@property(nonatomic) BOOL refused;
/// The key that went down in this view and is still held, or -1.
@property(nonatomic) NSInteger pressed;
@end

/// The window of the page the user pressed a key or the mouse in last, until `agb_page_used` is asked about it.
static __weak NSWindow *g_used;

@implementation AgbWebView
// A page's script could read the contents of a dropped or pasted file, where a terminal gets no more than its path. So no page
// gets one from WebKit, but for drops on a page opened with `--file-drops`.
- (BOOL)takes:(NSPasteboard *)board {
    return self.onFiles && (has_files(board) || (![board availableTypeFromArray:@[ NSPasteboardTypeString ]] &&
                                                 [board availableTypeFromArray:@[ NSPasteboardTypePNG, NSPasteboardTypeTIFF ]]));
}
- (BOOL)refusesDrag:(NSPasteboard *)board { return has_promises(board) || (!self.leavesDrops && has_files(board)); }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)drag {
    if ([self takes:drag.draggingPasteboard]) return NSDragOperationCopy;
    if ([self refusesDrag:drag.draggingPasteboard]) return NSDragOperationNone;
    self.draggedIn = YES;
    return [super draggingEntered:drag];
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)drag {
    if (self.draggedIn) return [super draggingUpdated:drag];
    return [self takes:drag.draggingPasteboard] ? NSDragOperationCopy : NSDragOperationNone;
}
// WebKit counts the items of a drag from its own beginning of it, so it hears of no end without one.
- (void)draggingExited:(id<NSDraggingInfo>)drag {
    if (self.draggedIn) [super draggingExited:drag];
    self.draggedIn = NO;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)drag {
    BOOL own = self.draggedIn;
    self.draggedIn = NO;
    if (own) return [super performDragOperation:drag];
    if (![self takes:drag.draggingPasteboard]) return NO;
    NSPoint p = [self convertPoint:drag.draggingLocation fromView:nil];
    if (!self.isFlipped) p.y = self.bounds.size.height - p.y;
    // In the page's own pixels.
    return self.onFiles(drag.draggingPasteboard, YES, NSMakePoint(p.x / self.pageZoom, p.y / self.pageZoom));
}
/// Whether a paste of `board` ends here: the page takes the files as paths, or nothing of them.
- (BOOL)keepsPaste:(NSPasteboard *)board {
    if ([self takes:board]) { self.onFiles(board, NO, NSZeroPoint); return YES; }
    if (!has_files(board) && !has_promises(board)) return NO;
    if (!hidden_run()) NSBeep();
    return YES;
}
- (void)paste:(id)sender { if (![self keepsPaste:NSPasteboard.generalPasteboard]) [super paste:sender]; }
- (void)pasteAsPlainText:(id)sender { if (![self keepsPaste:NSPasteboard.generalPasteboard]) [super pasteAsPlainText:sender]; }
- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)board {
    if ([self takes:board]) return self.onFiles(board, NO, NSZeroPoint);
    return !has_files(board) && !has_promises(board) && [super readSelectionFromPasteboard:board];
}
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event {
    [super willOpenMenu:menu withEvent:event];
    for (NSMenuItem *item in menu.itemArray) {
        if (![item.identifier isEqualToString:@"WKMenuItemIdentifierPaste"] || !item.action) continue;
        AgbMenuPaste *own = [AgbMenuPaste new];
        own.web = self;
        own.target = item.target;
        own.action = item.action;
        self.menuPaste = own;
        item.target = own;
        item.action = @selector(pasteFrom:);
    }
}
- (void)otherMouseDown:(NSEvent *)event { self.refused = NO; [super otherMouseDown:event]; }
- (void)mouseDown:(NSEvent *)event { g_used = self.window; self.refused = NO; [super mouseDown:event]; }
- (BOOL)acceptsFirstResponder { return !self.quiet && super.acceptsFirstResponder; }
- (BOOL)canBecomeKeyView { return !self.quiet && super.canBecomeKeyView; }
- (BOOL)becomeFirstResponder {
    if (self.quiet || ![super becomeFirstResponder]) return NO;
    if (self.onFocus && !self.placing) self.onFocus();
    return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return self.quiet || [super acceptsFirstMouse:event]; }
// Control-Tab opens the switcher of recent sessions from a page too.
- (BOOL)switches:(NSEvent *)event {
    if (event.keyCode != kVK_Tab || !(event.modifierFlags & NSEventModifierFlagControl)) return NO;
    if (![self.window.firstResponder isKindOfClass:NSView.class] ||
        ![(NSView *)self.window.firstResponder isDescendantOf:self]) return NO;
    uint64_t held = 8 | (event.modifierFlags & NSEventModifierFlagShift ? 2 : 0) | (event.isARepeat ? 16 : 0);
    if (!event.isARepeat) self.pressed = -1;
    blood_ui_post_event(self.host, 7, held, NSTabCharacter, event.keyCode);
    return YES;
}
// The app's own shortcuts keep working while the page has the keyboard; editing ones stay with the page.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([self switches:event]) return YES;
    NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    unichar code = key.length ? [key characterAtIndex:0] : 0;
    BOOL line = !(mods & (NSEventModifierFlagOption | NSEventModifierFlagControl)) &&
        (code == NSDeleteCharacter || code == NSLeftArrowFunctionKey || code == NSRightArrowFunctionKey);
    // In a layout without Latin letters only `characters` has the one that Cmd makes of the key, a period too.
    NSArray *edits = @[ @"c", @"v", @"x", @"a", @"z" ];
    BOOL edit = [edits containsObject:key] || [edits containsObject:event.characters.lowercaseString ?: @""];
    BOOL cancel = self.cancels && self.window.firstResponder == self && (mods & ~NSEventModifierFlagCapsLock) == NSEventModifierFlagCommand && [event.characters isEqualToString:@"."];
    // WebKit has a paste of its own for the key, which does not go by `paste:` in every version.
    BOOL pastes = (mods & NSEventModifierFlagCommand) && ([key isEqualToString:@"v"] || [event.characters.lowercaseString isEqualToString:@"v"]) &&
        [self.window.firstResponder isKindOfClass:NSView.class] && [(NSView *)self.window.firstResponder isDescendantOf:self];
    if (pastes && (has_files(NSPasteboard.generalPasteboard) || [self takes:NSPasteboard.generalPasteboard])) {
        g_used = self.window;
        if (!event.isARepeat) [self keepsPaste:NSPasteboard.generalPasteboard];
        return YES;
    }
    if (cancel) g_used = self.window;
    if (cancel && event.isARepeat) return YES;
    // AppKit knows Cmd-period only by the letter without Cmd, so the page gets the event of a Latin layout.
    if (cancel && ![key isEqualToString:@"."])
        event = [NSEvent keyEventWithType:event.type location:event.locationInWindow modifierFlags:event.modifierFlags timestamp:event.timestamp
                             windowNumber:event.windowNumber context:nil characters:@"." charactersIgnoringModifiers:@"." isARepeat:NO keyCode:event.keyCode];
    if ((mods & NSEventModifierFlagCommand) && !line && !edit && !cancel) {
        if (![self.window.firstResponder isKindOfClass:NSView.class] ||
            ![(NSView *)self.window.firstResponder isDescendantOf:self]) return NO;
        if ([NSApp.mainMenu performKeyEquivalent:event]) return YES;
        // The library reads its keys before AppKit does, so one that comes back from a page is put in its queue.
        NSString *base = [event charactersByApplyingModifiers:0].lowercaseString;
        BOOL named = code < 32 || code == NSDeleteCharacter || code >= 0xF700;
        uint64_t held = 1 | (mods & NSEventModifierFlagShift ? 2 : 0) | (mods & NSEventModifierFlagOption ? 4 : 0) |
            (mods & NSEventModifierFlagControl ? 8 : 0) | (event.isARepeat ? 16 : 0);
        if (code == NSEnterCharacter) code = NSCarriageReturnCharacter;
        blood_ui_post_event(self.host, 7, held, named || !base.length ? code : [base characterAtIndex:0], event.keyCode);
        return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)keyDown:(NSEvent *)event {
    g_used = self.window;
    if ([self switches:event]) return;
    // A Tab or Esc that went down in the switcher may still be held when the page gets the keyboard.
    if (!event.isARepeat) self.pressed = event.keyCode;
    else if ((event.keyCode == kVK_Tab || event.keyCode == kVK_Escape) && self.pressed != event.keyCode) return;
    if (self.cancels && event.isARepeat && event.keyCode == kVK_Escape) return;
    self.refused = NO;
    [super keyDown:event];
}
- (void)keyUp:(NSEvent *)event {
    if (self.pressed == event.keyCode) self.pressed = -1;
    [super keyUp:event];
}
// An Esc the page has no use for comes back from WebKit as this. It stops here: up the responder chain the window would
// leave full screen on it.
- (void)cancelOperation:(id)sender {
    if (self.onCancel) self.onCancel();
}
@end

static NSArray<NSPasteboardType> *dragged_types(void);

/// The ground of a page. What the app draws over a page shows through a hole in it, since views lie above all of its drawing.
@interface AgbBox : NSView
/// Each hole: x, y, width, height and radius, from the top left of the box, and 1 when it takes every click, else 0.
@property(nonatomic, strong) NSData *holes;
/// Dims a page that lies behind a floating overlay and leaves every click and drop to the app's own view.
@property(nonatomic, strong) NSView *lid;
@end

@interface AgbLid : NSView <NSDraggingDestination>
@property(nonatomic, weak) NSView<NSDraggingDestination> *shell;
@end

@implementation AgbLid
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)drag { return [self.shell draggingEntered:drag]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)drag { return [self.shell draggingUpdated:drag]; }
- (void)draggingExited:(id<NSDraggingInfo>)drag { [self.shell draggingExited:drag]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)drag { return [self.shell performDragOperation:drag]; }
@end

static const size_t kHole = 6;

@implementation AgbBox
- (const float *)at:(size_t)i { return (const float *)self.holes.bytes + i * kHole; }
- (NSRect)hole:(size_t)i {
    const float *f = [self at:i];
    return NSMakeRect(f[0], self.bounds.size.height - f[1] - f[3], f[2], f[3]);
}
- (size_t)count { return self.holes.length / (kHole * sizeof(float)); }
- (NSView *)hitTest:(NSPoint)point {
    if (self.lid) return nil;
    // Without a lid the holes are those of a strip, which has buttons and takes everything, a message and a HUD. The links of that
    // take ⌘ and ⌘⌥, `hl_chord`, and all else goes to what is below it.
    // Moves always go to the app, which has to know the link under a resting pointer when ⌘ comes down.
    NSEventModifierFlags held = NSEvent.modifierFlags;
    BOOL chord = (held & NSEventModifierFlagCommand) && !(held & (NSEventModifierFlagShift | NSEventModifierFlagControl));
    BOOL all = chord || NSApp.currentEvent.type == NSEventTypeMouseMoved;
    NSPoint p = [self convertPoint:point fromView:self.superview];
    for (size_t i = 0; i < self.count; i++) if ((all || [self at:i][5] != 0) && NSPointInRect(p, [self hole:i])) return nil;
    return [super hitTest:point];
}
/// Cuts the holes out of what is drawn.
- (void)cut {
    if (!self.count) { self.layer.mask = nil; return; }
    CGPathRef path = CGPathCreateWithRect(NSRectToCGRect(self.bounds), NULL);
    for (size_t i = 0; i < self.count; i++) {
        CGRect at = NSRectToCGRect([self hole:i]);
        CGFloat radius = MIN([self at:i][4], MIN(at.size.width, at.size.height) / 2);
        CGPathRef hole = CGPathCreateWithRoundedRect(at, radius, radius, NULL);
        // Holes may overlap, so each is taken out of what is left.
        CGPathRef rest = CGPathCreateCopyBySubtractingPath(path, hole, false);
        CGPathRelease(hole);
        CGPathRelease(path);
        path = rest;
    }
    CAShapeLayer *mask = [CAShapeLayer layer];
    mask.frame = NSRectToCGRect(self.bounds);
    mask.path = path;
    CGPathRelease(path);
    self.layer.mask = mask;
}
@end

@implementation AgbMenuPaste
- (void)pasteFrom:(NSMenuItem *)item {
    if (![self.web keepsPaste:NSPasteboard.generalPasteboard]) [NSApp sendAction:self.action to:self.target from:item];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item { return item.isEnabled; }
@end

@interface AgbPage : NSObject <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply>
@property uint64_t ident, host, wake;
/// The number the app gave to the last load it asked for.
@property uint64_t load;
@property AgbFlags flags;
@property(strong) AgbBox *box;
@property(strong) NSView *strip;
@property(strong) NSTextField *label, *source;
@property(strong) AgbWebView *web;
// `file` is the one the page was opened with, none for a web address.
@property(strong) NSURL *home, *grant, *file;
// The address of the document on screen. `web.URL` is that of a load still to come, and a page can start one that
// never does. Within the site shown it is taken at once, since a document can change its own address too.
@property(strong) NSURL *shown;
@property(copy) NSString *session, *window;
/// Whether the document on screen is one that the app itself loaded. Of a page of another Mac only that one can ask its Mac.
@property BOOL given;
/// Whether that document is the page's own, not a text that the app put in its place.
@property BOOL own;
/// Whether the last load has come to its end. What the page itself loads later is no part of that.
@property BOOL ended;
/// Whether it ended because the page went where it may not. The page can still go somewhere else then.
@property BOOL refused;
/// The request that the next files answer, and which one it is. While `saving`, the app saves a picture for it.
@property(copy) void (^files)(id, NSString *);
@property uint64_t turn;
@property BOOL saving;
@end

/// Queues an event and wakes the app with `wake` on `host`.
static void post(uint64_t host, uint64_t wake, NSDictionary *event) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:event options:0 error:nil];
    if (!data) return;
    if (!g_events) g_events = [NSMutableArray new];
    [g_events addObject:data];
    if (host) blood_ui_post_event(host, wake, 0, 0, 0);
}

static void emit(AgbPage *page, NSString *kind, NSDictionary *more) {
    NSMutableDictionary *e = [@{ @"page" : @(page.ident), @"kind" : kind } mutableCopy];
    [e addEntriesFromDictionary:more ?: @{}];
    post(page.host, page.wake, e);
}

static const void *kLoad = &kLoad, *kGiven = &kGiven, *kNote = &kNote;

/// Marks a navigation as part of the load `number`.
static void number_load(WKNavigation *n, uint64_t number) {
    if (n) objc_setAssociatedObject(n, kLoad, @(number), OBJC_ASSOCIATION_RETAIN);
}

/// The same for a load that the app starts.
static void give_load(WKNavigation *n, uint64_t number) {
    number_load(n, number);
    if (n) objc_setAssociatedObject(n, kGiven, @YES, OBJC_ASSOCIATION_RETAIN);
}

/// Of which load a navigation is: WebKit can still report the end of one after the app has asked for the next. One without a
/// mark counts for the last load, and so does one that is refused, since WebKit does not say which it is.
static NSNumber *load_of(AgbPage *page, WKNavigation *n) { return (n ? objc_getAssociatedObject(n, kLoad) : nil) ?: @(page.load); }

static BOOL same_site(NSURL *a, NSURL *b) {
    return [a.scheme.lowercaseString isEqual:b.scheme.lowercaseString] && [a.host.lowercaseString isEqual:b.host.lowercaseString] &&
           (a.port ?: @0).intValue == (b.port ?: @0).intValue;
}

/// The most that a page of another Mac may ask at once: `AY_MAX_LINE`.
static const NSUInteger kMostAsked = 65536;

@implementation AgbPage
/// Tells the app how the load `number` ended: with `why` it failed.
- (void)end:(NSNumber *)number why:(NSString *)why {
    if (number.unsignedLongLongValue == self.load) { self.ended = YES; self.refused = NO; }
    if (why) emit(self, @"failed", @{ @"load" : number, @"error" : why });
    else emit(self, @"loaded", @{ @"load" : number });
}
/// The last load ends because the page went where it may not.
- (void)barred:(NSString *)why {
    [self end:@(self.load) why:why];
    self.refused = YES;
}
/// Where the page is. One that may go to other sites counts as there once their document shows.
- (NSURL *)at { return (self.flags & AgbBrowse) ? (self.shown ?: self.home) : self.web.URL; }
- (void)report {
    NSString *title = self.web.title ?: @"", *at = [self at].absoluteString ?: @"";
    emit(self, @"state", @{ @"title" : title, @"url" : at, @"loading" : @(self.web.isLoading),
                            @"back" : @(self.web.canGoBack), @"forward" : @(self.web.canGoForward) });
}
- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)c context:(void *)x {
    if (same_site(self.web.URL, self.shown)) self.shown = self.web.URL;
    [self report];
}
/// Ends the open request for files. A picture still being saved for it goes nowhere.
- (void)endFiles:(NSString *)why {
    void (^open)(id, NSString *) = self.files;
    self.files = nil;
    self.saving = NO;
    self.turn++;
    if (open) open(nil, why);
}
- (void)giveFiles:(NSArray<NSString *> *)paths drop:(BOOL)drop at:(NSPoint)at {
    void (^open)(id, NSString *) = self.files;
    self.files = nil;
    self.saving = NO;
    NSMutableDictionary *detail = [@{ @"paths" : paths, @"kind" : drop ? @"drop" : @"paste" } mutableCopy];
    if (drop) { detail[@"x"] = @(at.x); detail[@"y"] = @(at.y); }
    if (open) open(detail, nil);
}
/// The window says why, but may do so behind the page.
- (BOOL)refuse:(NSString *)why {
    if (!hidden_run()) NSBeep();
    emit(self, @"refused", @{ @"why" : why });
    return NO;
}
- (BOOL)takeFiles:(NSPasteboard *)board drop:(BOOL)drop at:(NSPoint)at {
    if (!self.files || self.saving) {
        return [self refuse:@"The page isn't ready to receive files"];
    }
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSURL *url in files_on(board)) if (url.filePathURL.path.length) [paths addObject:url.filePathURL.path];
    if (paths.count) { [self giveFiles:paths drop:drop at:at]; return YES; }
    BOOL large = NO;
    NSData *picture = dragged_picture(board, &large);
    if (!picture.length) {
        return [self refuse:large ? @"The picture is too large" : @"The picture could not be read"];
    }
    g_dropped = picture;
    self.saving = YES;
    emit(self, @"files", @{ @"turn" : @(self.turn), @"drop" : @(drop), @"x" : @(at.x), @"y" : @(at.y) });
    return YES;
}
- (void)webView:(WKWebView *)w didCommitNavigation:(WKNavigation *)n {
    if (self.flags & AgbAccept) [self endFiles:@"document changed"];
    self.given = n && objc_getAssociatedObject(n, kGiven) != nil;
    self.own = !(n && objc_getAssociatedObject(n, kNote));
    if ((self.flags & AgbAway) && (self.flags & AgbBridge)) emit(self, @"left", nil);
    self.shown = w.URL;
    [self report];
}

- (BOOL)allows:(NSURL *)url {
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqual:@"about"]) return YES;
    if (url.isFileURL) {
        if (!self.grant) return NO;
        NSString *root = self.grant.URLByResolvingSymlinksInPath.path, *path = url.URLByResolvingSymlinksInPath.path;
        return [path isEqual:root] || [path hasPrefix:[root stringByAppendingString:@"/"]];
    }
    if (![scheme isEqual:@"http"] && ![scheme isEqual:@"https"]) return NO;
    if (!self.home || self.home.isFileURL) return NO;
    if (self.flags & AgbBrowse) return YES;
    return same_site(url, self.home);
}

/// Whether a page goes on over plain http to a site that is not on this Mac or its network: `pg_exposed`, for where a
/// redirect, a script or a link leads: change both together. The transport security of the bundle lets addresses by
/// number through.
- (BOOL)exposed:(NSURL *)url {
    if (![url.scheme.lowercaseString isEqual:@"http"]) return NO;
    NSString *host = url.host.lowercaseString ?: @"";
    struct in_addr four;
    struct in6_addr six;
    if (inet_pton(AF_INET, host.UTF8String, &four) == 1) {
        uint32_t a = ntohl(four.s_addr);
        return !(a >> 24 == 127 || a >> 24 == 10 || a >> 20 == 0xac1 || a >> 16 == 0xc0a8 || a >> 16 == 0xa9fe);
    }
    if (inet_pton(AF_INET6, [host stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"[]"]].UTF8String, &six) == 1)
        return !(IN6_IS_ADDR_LOOPBACK(&six) || IN6_IS_ADDR_LINKLOCAL(&six) || (six.s6_addr[0] & 0xfe) == 0xfc);
    return !host.length || ([host containsString:@"."] && ![host hasSuffix:@".local"] && ![host hasSuffix:@".localhost"]);
}

/// Whether a page of another Mac leads to this one's loopback: `fp_loopback`, for where a redirect, a script, a link or a
/// frame goes: change both together.
- (BOOL)astray:(NSURL *)url {
    if (!(self.flags & AgbAway) || url.isFileURL) return NO;
    // The port that ssh forwards for this page: the app loads no other address of the loopback.
    if (self.home && !self.home.isFileURL && same_site(url, self.home)) return NO;
    NSString *host = [url.host.lowercaseString ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"[]"]];
    struct in_addr four;
    struct in6_addr six;
    if (inet_pton(AF_INET, host.UTF8String, &four) == 1) return ntohl(four.s_addr) >> 24 == 127 || four.s_addr == 0;
    if (inet_pton(AF_INET6, host.UTF8String, &six) == 1)
        return IN6_IS_ADDR_LOOPBACK(&six) || IN6_IS_ADDR_UNSPECIFIED(&six) ||
               (IN6_IS_ADDR_V4MAPPED(&six) && (six.s6_addr[12] == 127 || !(six.s6_addr[12] | six.s6_addr[13] | six.s6_addr[14] | six.s6_addr[15])));
    if ([host hasSuffix:@"."]) host = [host substringToIndex:host.length - 1];
    return [host isEqual:@"localhost"] || [host hasSuffix:@".localhost"];
}

/// Asks whether to open the link in the browser, and returns whether it does. The question takes the keyboard, and a
/// script can press a link too, so only the user's own press in a page on screen gets it, and Return does not open
/// the link. One that leads `astray` is only named.
- (BOOL)offer:(WKNavigationAction *)a astray:(BOOL)astray {
    NSURL *url = a.request.URL;
    NSString *scheme = url.scheme.lowercaseString;
    NSWindow *window = self.box.window;
    if (a.navigationType != WKNavigationTypeLinkActivated) return NO;
    if ([a respondsToSelector:@selector(_isUserInitiated)] && !a._isUserInitiated) return NO;
    if (!([scheme isEqual:@"http"] || [scheme isEqual:@"https"])) return NO;
    if ((self.web.refused && !astray) || !window.isVisible || window.attachedSheet || self.web.isHiddenOrHasHiddenAncestor) return NO;
    NSAlert *alert = [NSAlert new];
    alert.messageText = astray ? @"A page of another Mac cannot open this Mac's loopback" : @"Open this link in the browser?";
    alert.informativeText = [NSString stringWithFormat:@"%@://%@", scheme, url.host ?: @""];
    [alert addButtonWithTitle:astray ? @"OK" : @"Cancel"];
    if (!astray) [alert addButtonWithTitle:@"Open"];
    __weak AgbWebView *web = self.web;
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse r) {
        if (r == NSAlertSecondButtonReturn) [NSWorkspace.sharedWorkspace openURL:url];
        else if (!astray) web.refused = YES;
    }];
    return YES;
}

- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a
    preferences:(WKWebpagePreferences *)p decisionHandler:(void (^)(WKNavigationActionPolicy, WKWebpagePreferences *))done {
    p.allowsContentJavaScript = (self.flags & AgbScript) != 0;
    BOOL frame = a.targetFrame && !a.targetFrame.isMainFrame;
    // A frame may show what an image could: any web page, but only files inside the grant.
    BOOL ok = a.targetFrame && ([self allows:a.request.URL] || (frame && !a.request.URL.isFileURL));
    BOOL exposed = ok && [self exposed:a.request.URL];
    BOOL astray = [self astray:a.request.URL];
    if (exposed || astray) ok = NO;
    BOOL asked = !ok && [self offer:a astray:astray];
    if (astray && a.targetFrame && !frame && !asked) [self barred:@"a page of another Mac cannot open this Mac's loopback"];
    if (exposed && !frame && !asked) [self barred:[NSString stringWithFormat:@"%@: plain http is only for this Mac and its network", a.request.URL.host]];
    // Sent elsewhere by a redirect or a script while it loads: that load fails, also when an earlier document is still on show.
    // One whose document goes on loading ends once more, as loaded.
    // Only the site is named: the rest can hold a login, and the reason goes to the Mac that the page is from.
    if (!ok && !exposed && !astray && !asked && a.targetFrame && !frame && !self.ended && a.navigationType != WKNavigationTypeLinkActivated)
        [self barred:[NSString stringWithFormat:@"the page may not go to %@", a.request.URL.host ?: a.request.URL.scheme]];
    done(ok ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel, p);
}
- (void)webView:(WKWebView *)w decidePolicyForNavigationResponse:(WKNavigationResponse *)r
    decisionHandler:(void (^)(WKNavigationResponsePolicy))done {
    done(r.canShowMIMEType ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyCancel);
}
/// One that the page itself starts belongs to the load it starts under.
- (void)webView:(WKWebView *)w didStartProvisionalNavigation:(WKNavigation *)n {
    number_load(n, load_of(self, n).unsignedLongLongValue);
    if (self.refused) self.refused = self.ended = NO;
}
- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n { [self end:load_of(self, n) why:nil]; [self report]; }
/// WebKit broke the load off when the page stopped it, when another one took its place, or when the answer is nothing it can
/// show, as a file to download (102). The page that is on show then stays, also when this was to load it again, and one
/// that has shown nothing yet failed.
- (void)failed:(NSError *)e in:(WKNavigation *)n {
    NSNumber *number = load_of(self, n);
    BOOL off = ([e.domain isEqual:NSURLErrorDomain] && e.code == NSURLErrorCancelled) || ([e.domain isEqual:@"WebKitErrorDomain"] && e.code == 102);
    if (off) {
        // The one that took its place has an end of its own, and an address that was refused has said why.
        if (number.unsignedLongLongValue != self.load || self.ended || self.web.isLoading) return;
        if (self.own) { [self end:number why:nil]; [self report]; return; }
    }
    [self end:number why:e.localizedDescription ?: @"load failed"];
}
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e in:n]; }
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e in:n]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w {
    [self endFiles:@"page closed"];
    self.shown = nil;
    self.given = self.own = NO;
    if ((self.flags & AgbAway) && (self.flags & AgbBridge)) emit(self, @"left", nil);
    [self report];
    [self end:@(self.load) why:@"the page's process ended"];
}
- (void)webViewDidClose:(WKWebView *)w { emit(self, @"closed", nil); }
- (WKWebView *)webView:(WKWebView *)w createWebViewWithConfiguration:(WKWebViewConfiguration *)c
    forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
    [self offer:a astray:[self astray:a.request.URL]];
    return nil;
}
- (void)webView:(WKWebView *)w runOpenPanelWithParameters:(WKOpenPanelParameters *)p initiatedByFrame:(WKFrameInfo *)f
    completionHandler:(void (^)(NSArray<NSURL *> *))done { done(nil); }
- (void)webView:(WKWebView *)w requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)o initiatedByFrame:(WKFrameInfo *)f
    type:(WKMediaCaptureType)t decisionHandler:(void (^)(WKPermissionDecision))done { done(WKPermissionDecisionDeny); }

- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m
    replyHandler:(void (^)(id, NSString *))reply {
    if ([m.name isEqual:@"agtermFiles"]) {
        if (!m.frameInfo.isMainFrame) return reply(nil, @"requests from frames are refused");
        [self endFiles:@"document changed"];
        self.files = reply;
        return;
    }
    if (!m.frameInfo.isMainFrame || ![m.body isKindOfClass:NSDictionary.class] || ![NSJSONSerialization isValidJSONObject:m.body]) {
        return reply(nil, @"invalid request");
    }
    if (self.flags & AgbViewer) {
        emit(self, @"view", m.body);
        return reply(@YES, nil);
    }
    if (self.flags & AgbAway) {
        // It is for that Mac, which puts in what is missing. Nothing of it runs here.
        if (!self.given) return reply(nil, @"this document cannot ask the other Mac");
        NSData *line = [NSJSONSerialization dataWithJSONObject:m.body options:0 error:nil];
        if (line.length > kMostAsked) return reply(nil, @"the request is too large");
        uint64_t rid = g_next_reply++;
        g_replies[@(rid)] = reply;
        emit(self, @"asks", @{ @"reply" : @(rid), @"line" : [[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding] });
        return;
    }
    NSMutableDictionary *req = [m.body mutableCopy];
    // `AY_BARRED` and `ay_run` say the same for a page that another Mac shows: change both together.
    NSString *cmd = [req[@"cmd"] isKindOfClass:NSString.class] ? req[@"cmd"] : @"";
    if ([@[ @"session.overlay.page", @"window.input", @"insert", @"insert.submit", @"job.done", @"install.done" ] containsObject:cmd]) {
        return reply(nil, [cmd stringByAppendingString:@" is not available to a page"]);
    }
    NSDictionary *args = [req[@"args"] isKindOfClass:NSDictionary.class] ? req[@"args"] : @{};
    BOOL named = [req[@"target"] isKindOfClass:NSString.class];
    // The page's own overlay is meant by a command that names neither a session nor a pane.
    BOOL own = !named && !args[@"pane"];
    if (!named) {
        [req removeObjectForKey:@"target"];
        if ([cmd hasPrefix:@"session."] && self.session.length) req[@"target"] = self.session;
        if ([cmd hasPrefix:@"window."]) req[@"target"] = self.window;
        if (!self.session.length && !args[@"window"] && ![cmd hasPrefix:@"window."]) {
            NSMutableDictionary *here = [args mutableCopy];
            here[@"window"] = self.window;
            req[@"args"] = here;
        }
    }
    NSString *line = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:req options:0 error:nil] encoding:NSUTF8StringEncoding];
    uint64_t rid = g_next_reply++;
    g_replies[@(rid)] = reply;
    emit(self, @"request", @{ @"reply" : @(rid), @"line" : line, @"own" : @(own) });
}

- (void)closeTapped { emit(self, @"close", nil); }
- (void)hideTapped { emit(self, @"hide", nil); }
// The app keeps the history of a viewer's page itself.
- (void)backTapped { if (self.flags & AgbViewer) emit(self, @"go", @{ @"to" : @"back" }); else [self.web goBack]; }
- (void)forwardTapped { if (self.flags & AgbViewer) emit(self, @"go", @{ @"to" : @"forward" }); else [self.web goForward]; }
- (void)reloadTapped { emit(self, @"reload", nil); }
- (void)browserTapped { if (!hidden_run()) agb_page_do(self.ident, 3); }
- (void)finderTapped { if (!hidden_run()) agb_page_do(self.ident, 4); }
- (void)linkTapped {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:[self outside].absoluteString ?: @"" forType:NSPasteboardTypeString];
}
/// What the page is outside the app: its own file, never one it went on to, or the web address it shows.
- (NSURL *)outside {
    NSURL *at = [self at];
    return self.file ?: ([@[ @"http", @"https" ] containsObject:at.scheme.lowercaseString ?: @""] ? at : self.home);
}
@end

static NSButton *strip_button(AgbPage *p, NSString *symbol, NSString *tip, SEL action) {
    NSButton *b = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:tip] target:p action:action];
    b.bordered = NO;
    b.toolTip = tip;
    b.refusesFirstResponder = YES;
    [b.widthAnchor constraintEqualToConstant:22].active = YES;
    return b;
}

static NSTextField *strip_label(NSColor *ink, NSLineBreakMode cut, NSLayoutPriority keep) {
    NSTextField *t = [NSTextField labelWithString:@""];
    t.textColor = ink;
    t.font = [NSFont systemFontOfSize:12];
    t.lineBreakMode = cut;
    [t setContentCompressionResistancePriority:keep forOrientation:NSLayoutConstraintOrientationHorizontal];
    return t;
}

/// The view that takes the terminal's keys, which the keyboard returns to when a page goes.
static NSView *shell_view(NSWindow *w) {
    for (NSView *v in w.contentView.subviews) if (v.acceptsFirstResponder && !v.isHidden) return v;
    return w.contentView;
}

/// Sleeps in the main run loop, where events, wakes and timers arrive as ever, and returns 1 if `ms` passed without any.
/// AppKit's own wait does the same with much more around it. Whatever ended this one is still to be taken from AppKit.
uint64_t agb_rest(uint64_t ms) {
    @autoreleasepool { return CFRunLoopRunInMode(kCFRunLoopDefaultMode, (double)ms / 1000.0, true) == kCFRunLoopRunTimedOut; }
}

static void end_wait(void) {
    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                   windowNumber:0 context:nil subtype:0 data1:0 data2:0];
    [NSApp postEvent:wake atStart:NO];
}

/// Lets SIGTERM and SIGHUP end the wait for events, `agb_rest` as well as AppKit's own. Their handler, `agb_watch_term`,
/// may not call AppKit; a dispatch source hears of the signal beside it.
void agb_term_wakes(void) {
    static dispatch_source_t sources[2];
    const int signals[2] = {SIGTERM, SIGHUP};
    for (int i = 0; i < 2; i++) {
        if (sources[i]) continue;
        sources[i] = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)signals[i], 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(sources[i], ^{ end_wait(); });
        dispatch_resume(sources[i]);
    }
}

/// The last event taken from AppKit's queue. Kept, so that no later one gets its address.
static NSEvent *g_taken;
void agb_taken_mark(void) { g_taken = NSApp.currentEvent; }
/// Whether an event was taken since `agb_taken_mark`. Polling one window takes the events of all.
uint64_t agb_taken_more(void) { return NSApp.currentEvent != g_taken; }

uint64_t agb_claim(const uint8_t *title, size_t title_len, uint64_t win) {
    if (!g_windows) {
        g_windows = [NSMapTable strongToWeakObjectsMapTable];
        g_pages = [NSMutableDictionary new];
        g_replies = [NSMutableDictionary new];
        if (!g_events) g_events = [NSMutableArray new];
    }
    NSString *want = str(title, title_len);
    for (NSWindow *w in NSApp.windows) {
        if (![w.title isEqualToString:want] || [g_windows.objectEnumerator.allObjects containsObject:w]) continue;
        [g_windows setObject:w forKey:@(win)];
        // The app keeps its own state; AppKit would encode the window over and over for nothing.
        w.restorable = NO;
        return 1;
    }
    return 0;
}

/// 1 when any part of the window can be seen, 0 when none, 2 for one that is not known. The first call begins to end the wait for events when that changes.
uint64_t agb_window_seen(uint64_t win) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidChangeOcclusionStateNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            (void)n;
            end_wait();
        }];
    });
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w) return 2;
    return (w.occlusionState & NSWindowOcclusionStateVisible) != 0;
}

uint64_t agb_page_open(uint64_t win, uint64_t host, uint64_t wake, uint64_t ident, uint64_t flags,
                       const uint8_t *css, size_t css_len,
                       const uint8_t *bg, size_t bg_len, const uint8_t *fg, size_t fg_len) {
    NSWindow *window = [g_windows objectForKey:@(win)];
    if (!window) return 0;
    @autoreleasepool {
        AgbPage *p = [AgbPage new];
        p.ident = ident; p.host = host; p.wake = wake; p.flags = flags;
        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        cfg.websiteDataStore = (flags & AgbPersistent) ? saved_store() : WKWebsiteDataStore.nonPersistentDataStore;
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = NO;
        // A file that names no encoding is UTF-8, as it is when shown without a folder grant.
        @try { [cfg.preferences setValue:@"UTF-8" forKey:@"defaultTextEncodingName"]; } @catch (NSException *e) { }
        WKUserContentController *ucc = cfg.userContentController;
        NSData *quoted = [NSJSONSerialization dataWithJSONObject:@[ str(css, css_len) ] options:0 error:nil];
        NSString *style = [NSString stringWithFormat:@"{const s=document.createElement('style');s.textContent=%@[0];"
            "(document.head||document.documentElement).prepend(s)}", [[NSString alloc] initWithData:quoted encoding:NSUTF8StringEncoding]];
        WKContentWorld *own = [WKContentWorld worldWithName:@"agterm"];
        [ucc addUserScript:[[WKUserScript alloc] initWithSource:style injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:own]];
        agb_insert_track(ucc);
        if (flags & AgbViewer) [ucc addScriptMessageHandlerWithReply:p contentWorld:own name:@"agterm"];
        if (flags & AgbBridge) {
            [ucc addScriptMessageHandlerWithReply:p contentWorld:own name:@"agterm"];
            [ucc addUserScript:[[WKUserScript alloc] initWithSource:kTagScript injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:own]];
            if (flags & AgbScript) {
                [ucc addScriptMessageHandlerWithReply:p contentWorld:WKContentWorld.pageWorld name:@"agterm"];
                [ucc addUserScript:[[WKUserScript alloc] initWithSource:kRequestScript injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:WKContentWorld.pageWorld]];
            }
        }
        if ((flags & AgbAccept) && (flags & AgbScript)) {
            [ucc addScriptMessageHandlerWithReply:p contentWorld:WKContentWorld.pageWorld name:@"agtermFiles"];
            [ucc addUserScript:[[WKUserScript alloc] initWithSource:kFilesScript injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:WKContentWorld.pageWorld]];
        }
        NSColor *ground = ns_color(str(bg, bg_len), NSColor.windowBackgroundColor), *ink = ns_color(str(fg, fg_len), NSColor.labelColor);
        p.box = [[AgbBox alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)];
        p.box.wantsLayer = YES;
        p.box.layer.backgroundColor = ground.CGColor;
        p.box.layer.masksToBounds = YES;
        p.box.hidden = YES;
        p.web = [[AgbWebView alloc] initWithFrame:p.box.bounds configuration:cfg];
        p.web.shell = shell_view(window);
        p.web.host = host;
        __weak AgbPage *page = p;
        p.web.onFocus = ^{ if (page) emit(page, @"focus", nil); };
        p.web.quiet = (flags & AgbPanel) != 0;
        p.web.leavesDrops = (flags & AgbDropsOn) != 0;
        if ((flags & AgbAccept) && (flags & AgbScript)) p.web.onFiles = ^BOOL(NSPasteboard *board, BOOL drop, NSPoint at) { return [page takeFiles:board drop:drop at:at]; };
        p.web.cancels = (flags & (AgbEsc | AgbViewer)) != 0;
        p.web.onCancel = ^{
            AgbPage *open = page;
            // The answer comes after a while, and the keyboard may have moved on.
            if (open && open.web.window.firstResponder == open.web) emit(open, @"cancel", nil);
        };
        p.web.navigationDelegate = p;
        p.web.UIDelegate = p;
        p.web.underPageBackgroundColor = ground;
        // A page calls `focus()` whenever it likes, and WebKit would take the keyboard for it. A click and the app still give it.
        if ([p.web respondsToSelector:@selector(_setShouldSuppressFirstResponderChanges:)]) [p.web _setShouldSuppressFirstResponderChanges:YES];
        [p.box addSubview:p.web];
        if (!(flags & AgbChromeless)) {
            // The title gives way first.
            p.label = strip_label(ink, NSLineBreakByTruncatingTail, 1);
            p.source = strip_label([ink colorWithAlphaComponent:0.55], NSLineBreakByTruncatingMiddle, 2);
            NSView *rest = [NSView new];
            [rest setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
            NSMutableArray *views = [NSMutableArray new];
            if (flags & AgbNavigation) {
                [views addObject:strip_button(p, @"chevron.left", @"Back", @selector(backTapped))];
                [views addObject:strip_button(p, @"chevron.right", @"Forward", @selector(forwardTapped))];
            }
            if (flags & (AgbNavigation | AgbRow)) [views addObject:strip_button(p, @"arrow.clockwise", @"Reload", @selector(reloadTapped))];
            [views addObjectsFromArray:@[ p.label, p.source, rest ]];
            // Only a file's or a site's own page can do without the app, not one made here of markdown.
            if ((flags & AgbNavigation) && !(flags & (AgbViewer | AgbFar))) {
                [views addObject:strip_button(p, @"safari", @"Open in Browser", @selector(browserTapped))];
                [views addObject:(flags & AgbBridge) ? strip_button(p, @"arrow.up.forward.app", @"Show in Finder", @selector(finderTapped))
                                                     : strip_button(p, @"link", @"Copy Link", @selector(linkTapped))];
            }
            if (!(flags & AgbRow)) [views addObject:strip_button(p, @"eye.slash", @"Hide", @selector(hideTapped))];
            [views addObject:strip_button(p, @"xmark", @"Close", @selector(closeTapped))];
            NSStackView *row = [NSStackView stackViewWithViews:views];
            row.translatesAutoresizingMaskIntoConstraints = YES;
            row.edgeInsets = NSEdgeInsetsMake(0, 10, 0, 8);
            row.appearance = [NSAppearance appearanceNamed:window.effectiveAppearance.name];
            p.strip = row;
            [p.box addSubview:row];
        }
        [p.web addObserver:p forKeyPath:@"title" options:0 context:NULL];
        [p.web addObserver:p forKeyPath:@"URL" options:0 context:NULL];
        [window.contentView addSubview:p.box positioned:NSWindowAbove relativeTo:nil];
        g_pages[@(ident)] = p;
    }
    return 1;
}

/// The session and window a page's commands act on when it names none, and the file it was opened with.
void agb_page_home(uint64_t ident, const uint8_t *session, size_t session_len, const uint8_t *window, size_t window_len,
                   const uint8_t *file, size_t file_len) {
    AgbPage *p = g_pages[@(ident)];
    p.session = str(session, session_len);
    p.window = str(window, window_len);
    p.file = file_len ? [NSURL fileURLWithPath:str(file, file_len) isDirectory:NO] : nil;
}

/// The page's strip: its title, where it comes from, dimmed, and that in full for the tooltip.
void agb_page_label(uint64_t ident, const uint8_t *title, size_t title_len, const uint8_t *source, size_t source_len,
                    const uint8_t *tip, size_t tip_len) {
    AgbPage *p = g_pages[@(ident)];
    p.label.stringValue = str(title, title_len);
    // Alone it can be a site, whose end says whose it is.
    p.label.lineBreakMode = source_len ? NSLineBreakByTruncatingTail : NSLineBreakByTruncatingMiddle;
    p.source.stringValue = source_len ? [@"·  " stringByAppendingString:str(source, source_len)] : @"";
    p.source.hidden = source_len == 0;
    p.label.toolTip = p.source.toolTip = str(tip, tip_len);
}

void agb_page_zoom(uint64_t ident, float zoom) {
    AgbPage *p = g_pages[@(ident)];
    p.web.pageZoom = zoom;
}

/// 0 fine, 1 not a regular file, 2 `dir` is not a folder, 3 `dir` is / or the home folder, 4 `file` is outside `dir`.
uint64_t agb_file_check(const uint8_t *file, size_t file_len, const uint8_t *dir, size_t dir_len) {
    NSString *f = [NSURL fileURLWithPath:str(file, file_len)].URLByResolvingSymlinksInPath.path;
    if (![[NSFileManager.defaultManager attributesOfItemAtPath:f error:nil].fileType isEqual:NSFileTypeRegular]) return 1;
    if (dir_len == 0) return 0;
    NSString *d = [NSURL fileURLWithPath:str(dir, dir_len)].URLByResolvingSymlinksInPath.path;
    BOOL folder = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:d isDirectory:&folder] || !folder) return 2;
    if ([d isEqual:@"/"] || [d isEqual:NSHomeDirectory().stringByResolvingSymlinksInPath]) return 3;
    return [f hasPrefix:[d stringByAppendingString:@"/"]] ? 0 : 4;
}

/// The kind of picture that the first bytes of a file say it is, nil for any that pages do not show.
static NSString *picture_kind(NSData *d) {
    const uint8_t *b = d.bytes;
    if (d.length >= 8 && !memcmp(b, "\x89PNG\r\n\x1a\n", 8)) return @"png";
    if (d.length >= 3 && !memcmp(b, "\xff\xd8\xff", 3)) return @"jpeg";
    if (d.length >= 6 && (!memcmp(b, "GIF87a", 6) || !memcmp(b, "GIF89a", 6))) return @"gif";
    if (d.length >= 12 && !memcmp(b, "RIFF", 4) && !memcmp(b + 8, "WEBP", 4)) return @"webp";
    return nil;
}

static BOOL is_pdf(NSData *d) { return d.length >= 5 && !memcmp(d.bytes, "%PDF-", 5); }

/// Loads a page under the list of blocked addresses `name`, which `rules` makes when it is needed first. Without the list the
/// page is not shown. `keep` it on disk too, for the next run.
static void load_guarded(AgbPage *p, NSString *name, BOOL keep, NSArray * (^rules)(void), WKNavigation * (^load)(WKWebView *)) {
    static NSMutableDictionary<NSString *, WKContentRuleList *> *lists;
    if (!lists) lists = [NSMutableDictionary new];
    __weak AgbPage *page = p;
    uint64_t number = p.load;
    void (^show)(void) = ^{
        AgbPage *open = page;
        // The list takes a while the first time, and another load may have come since.
        if (!open || !g_pages[@(open.ident)] || open.load != number) return;
        if (!lists[name]) {
            [open end:@(number) why:@"the network filter of this page could not be made"];
            return;
        }
        [open.web.configuration.userContentController removeAllContentRuleLists];
        [open.web.configuration.userContentController addContentRuleList:lists[name]];
        give_load(load(open.web), number);
    };
    if (lists[name]) return show();
    NSString *source = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rules() options:0 error:nil] encoding:NSUTF8StringEncoding];
    [WKContentRuleListStore.defaultStore compileContentRuleListForIdentifier:name encodedContentRuleList:source
        completionHandler:^(WKContentRuleList *made, NSError *e) {
            if (made) lists[name] = made;
            if (!keep) [WKContentRuleListStore.defaultStore removeContentRuleListForIdentifier:name completionHandler:^(NSError *gone) {}];
            show();
        }];
}

static NSDictionary *rule(NSString *filter, NSString *action) {
    return @{ @"trigger" : @{ @"url-filter" : filter }, @"action" : @{ @"type" : action } };
}

/// Lets a page reach no server. Its own policy, in the text, cannot stop the hints to connect to a site early or to look up its
/// name, which WebKit holds only against such a list.
static void load_sealed(AgbPage *p, WKNavigation * (^load)(WKWebView *)) {
    load_guarded(p, @"agterm-blood.sealed", YES, ^{
        return @[ rule(@"^https?://", @"block"), rule(@"^wss?://", @"block"), rule(@"^ftps?://", @"block") ];
    }, load);
}

/// Loads a page. One of another Mac gets nothing from this Mac's loopback, whatever asks for it: `astray:` is for where the page
/// goes, and this for what it fetches. Only the port that ssh forwards for it is open. A name of somebody's own that leads to
/// the loopback is not seen here.
static void load_fenced(AgbPage *p, WKNavigation * (^load)(WKWebView *)) {
    if (!(p.flags & AgbAway)) { give_load(load(p.web), p.load); return; }
    NSURL *home = p.home;
    p.home = nil;
    BOOL own = [p astray:home];
    p.home = home;
    NSString *site = own ? [NSString stringWithFormat:@"%@:%@", home.host.lowercaseString, home.port ?: @80] : @"";
    load_guarded(p, [@"agterm-blood.fence" stringByAppendingString:site], !own, ^{
        NSMutableArray *rules = [NSMutableArray new];
        for (NSString *host in @[ @"localhost\\.?[:/]", @"[^/:@]*\\.localhost\\.?[:/]", @"127\\.[0-9]+\\.[0-9]+\\.[0-9]+[:/]", @"0\\.0\\.0\\.0[:/]",
                                  @"\\[::1?\\]", @"\\[::ffff:7f", @"\\[::ffff:0:0\\]" ])
            [rules addObject:rule([@"^[a-z]+://([^/@]*@)?" stringByAppendingString:host], @"block")];
        if (own) {
            NSString *name = [home.host containsString:@":"] && ![home.host hasPrefix:@"["] ? [NSString stringWithFormat:@"[%@]", home.host] : home.host;
            NSString *open = [NSRegularExpression escapedPatternForString:[NSString stringWithFormat:@"%@:%@/", name.lowercaseString, home.port ?: @80]];
            for (NSString *scheme in @[ @"^https?://", @"^wss?://" ]) [rules addObject:rule([[scheme stringByAppendingString:@"([^/@]*@)?"] stringByAppendingString:open], @"ignore-previous-rules")];
        }
        return rules;
    }, load);
}

/// `kind`: 0 the text itself, 1 a file read from inside `grant`, 2 a web address, 3 a text that reaches no server,
/// 4 the picture or PDF that `agb_path_open` read, which reaches none either, 5 a text of the app in
/// the page's place. `number` comes back with `loaded` and `failed`.
uint64_t agb_page_load(uint64_t ident, uint64_t number, uint64_t kind, const uint8_t *source, size_t source_len, const uint8_t *grant, size_t grant_len) {
    AgbPage *p = g_pages[@(ident)];
    if (!p) return 0;
    p.load = number;
    p.ended = NO;
    __weak AgbPage *page = p;
    NSString *text = str(source, source_len);
    if (kind == 0) {
        load_fenced(p, ^(WKWebView *web) { return [web loadHTMLString:text baseURL:nil]; });
    } else if (kind == 5) {
        load_fenced(p, ^(WKWebView *web) {
            WKNavigation *n = [web loadHTMLString:text baseURL:nil];
            if (n) objc_setAssociatedObject(n, kNote, @YES, OBJC_ASSOCIATION_RETAIN);
            return n;
        });
    } else if (kind == 3) {
        load_sealed(p, ^(WKWebView *web) { return [web loadHTMLString:text baseURL:nil]; });
    } else if (kind == 4) {
        NSData *d = take_answer();
        NSString *kind = picture_kind(d);
        if (is_pdf(d)) {
            load_sealed(p, ^(WKWebView *web) { return [web loadData:d MIMEType:@"application/pdf" characterEncodingName:@"utf-8" baseURL:[NSURL URLWithString:@"about:blank"]]; });
        } else if (kind) {
            // WebKit shows nothing of a picture loaded as a page of its own from memory.
            NSString *html = [NSString stringWithFormat:@"<!doctype html><style>:root{color-scheme:light dark}body{margin:0;height:100vh;overflow:hidden}"
                                                        @"img{display:block;width:100%%;height:100%%;object-fit:contain}</style><img src=\"data:image/%@;base64,%@\">",
                                                        kind, [d base64EncodedStringWithOptions:0]];
            load_sealed(p, ^(WKWebView *web) { return [web loadHTMLString:html baseURL:nil]; });
        } else return 0;
    } else if (kind == 1) {
        p.home = [NSURL fileURLWithPath:text];
        p.grant = [NSURL fileURLWithPath:str(grant, grant_len) isDirectory:![str(grant, grant_len) isEqual:text]];
        load_fenced(p, ^(WKWebView *web) { return [web loadFileURL:page.home allowingReadAccessToURL:page.grant]; });
    } else {
        p.home = [NSURL URLWithString:text];
        if (!p.home) return 0;
        load_fenced(p, ^(WKWebView *web) { return [web loadRequest:[NSURLRequest requestWithURL:page.home]]; });
    }
    return 1;
}

/// Points from the top left of the window's content. `focus`: 1 gives the page the keyboard, 2 takes it back.
void agb_page_place(uint64_t ident, float x, float y, float w, float h, float radius, uint64_t shown, uint64_t focus) {
    AgbPage *p = g_pages[@(ident)];
    NSView *root = p.box.superview;
    if (!root) return;
    CGFloat top = root.isFlipped ? y : root.bounds.size.height - y - h;
    p.box.frame = NSMakeRect(x, top, w, h);
    p.box.layer.cornerRadius = radius;
    CGFloat bar = p.strip ? kStripHeight : 0;
    p.web.frame = NSMakeRect(0, 0, w, MAX(0, h - bar));
    p.strip.frame = NSMakeRect(0, h - bar, w, bar);
    BOOL had = [root.window.firstResponder isKindOfClass:NSView.class] && [(NSView *)root.window.firstResponder isDescendantOf:p.box];
    if ((!shown || focus == 2) && had) [root.window makeFirstResponder:p.web.shell];
    p.box.hidden = !shown;
    p.web.placing = YES;
    if (shown && focus == 1 && !had) [root.window makeFirstResponder:p.web];
    p.web.placing = NO;
}

/// After `agb_page_place`: `under` 1 when the page lies behind a floating overlay, which dims it by `dim`; `holes` as in
/// `AgbBox`, from the top left of the page.
void agb_page_under(uint64_t ident, uint64_t under, float dim, const float *holes, size_t count) {
    AgbPage *p = g_pages[@(ident)];
    if (!p) return;
    p.box.holes = [NSData dataWithBytes:holes length:count * sizeof(float)];
    [p.box cut];
    if (!under && !p.box.lid) return;
    // The pointer moves over a page wherever it lies, and would change its look there.
    if ([p.web respondsToSelector:@selector(_setIgnoresMouseMoveEvents:)]) [p.web _setIgnoresMouseMoveEvents:under != 0];
    if (!under) {
        [p.box.lid removeFromSuperview];
        p.box.lid = nil;
        return;
    }
    if (!p.box.lid) {
        AgbLid *lid = [[AgbLid alloc] initWithFrame:p.box.bounds];
        lid.shell = (NSView<NSDraggingDestination> *)p.web.shell;
        lid.wantsLayer = YES;
        [lid registerForDraggedTypes:dragged_types()];
        [p.box addSubview:lid];
        p.box.lid = lid;
    }
    p.box.lid.frame = p.box.bounds;
    p.box.lid.layer.backgroundColor = [[NSColor colorWithCGColor:p.box.layer.backgroundColor] colorWithAlphaComponent:dim].CGColor;
}

/// Loads what the page shows now once more, as the load `number`. 0 when there is none, until a first load has got through.
uint64_t agb_page_reload(uint64_t ident, uint64_t number) {
    AgbPage *p = g_pages[@(ident)];
    if (!p.web.backForwardList.currentItem) return 0;
    p.load = number;
    p.ended = NO;
    if (p.given) give_load([p.web reload], number); else number_load([p.web reload], number);
    return 1;
}

/// `op`: 1 back, 2 forward, 3 open in the browser, 4 show in Finder, 5 take the keyboard.
uint64_t agb_page_do(uint64_t ident, uint64_t op) {
    AgbPage *p = g_pages[@(ident)];
    if (!p) return 0;
    switch (op) {
        case 1: return [p.web goBack] != nil;
        case 2: return [p.web goForward] != nil;
        case 3: {
            // The browser itself, not what opens the file's type.
            NSURL *u = [p outside], *app = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:@"https://example.com"]];
            if (!u || !app) return 0;
            [NSWorkspace.sharedWorkspace openURLs:@[ u ] withApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:nil];
            return 1;
        }
        case 4: {
            NSURL *u = p.web.URL.isFileURL ? p.web.URL : p.file;
            if (!u.isFileURL) return 0;
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ u ]];
            return 1;
        }
        case 5: return [p.web.window makeFirstResponder:p.web];
    }
    return 0;
}

void agb_page_close(uint64_t ident) {
    AgbPage *p = g_pages[@(ident)];
    if (!p) return;
    [p endFiles:@"page closed"];
    p.web.onFiles = nil;
    NSWindow *w = p.box.window;
    BOOL had = [w.firstResponder isKindOfClass:NSView.class] && [(NSView *)w.firstResponder isDescendantOf:p.box];
    [p.web removeObserver:p forKeyPath:@"title"];
    [p.web removeObserver:p forKeyPath:@"URL"];
    p.web.navigationDelegate = nil;
    p.web.UIDelegate = nil;
    [p.web stopLoading];
    [p.web.configuration.userContentController removeAllScriptMessageHandlers];
    [p.web.configuration.userContentController removeAllUserScripts];
    if (had) [w makeFirstResponder:p.web.shell];
    [p.box removeFromSuperview];
    [g_pages removeObjectForKey:@(ident)];
}

/// Gives a page the picture that was dropped or pasted there, saved at `path`; none when that failed. `turn` is the request it
/// was for: the page may have gone on meanwhile.
void agb_page_files(uint64_t ident, uint64_t turn, uint64_t drop, float x, float y, const uint8_t *path, size_t path_len) {
    AgbPage *p = g_pages[@(ident)];
    if (!p || p.turn != turn || !p.saving) return;
    p.saving = NO;
    if (path_len) [p giveFiles:@[ str(path, path_len) ] drop:drop != 0 at:NSMakePoint(x, y)];
}

void agb_reply(uint64_t rid, const uint8_t *line, size_t line_len) {
    void (^reply)(id, NSString *) = g_replies[@(rid)];
    if (!reply) return;
    [g_replies removeObjectForKey:@(rid)];
    NSDictionary *r = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:line_len] options:0 error:nil];
    if (![r isKindOfClass:NSDictionary.class]) return reply(nil, @"invalid reply");
    if (![r[@"ok"] boolValue]) return reply(nil, r[@"error"] ?: @"refused");
    reply(r[@"result"] ?: @{}, nil);
}

uint64_t agb_events(void) { return g_events.count; }

/// Copies the oldest event out. Returns its size, 0 when there is none; one larger than `out` stays queued.
size_t agb_event(uint8_t *out, size_t cap) {
    NSData *e = g_events.firstObject;
    if (!e) return 0;
    size_t n = copy_out(e, out, cap);
    if (n <= cap) [g_events removeObjectAtIndex:0];
    return n;
}

static BOOL spin(BOOL *done, NSTimeInterval seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!*done && end.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return *done;
}

// 0 idle, 1 removing, 2 removed and not yet told.
static uint64_t g_clear;

/// Starts removing the saved store, which can take WebKit seconds. Returns how many pages keep the store in
/// use; it starts only at 0.
uint64_t agb_browser_clear(void) {
    uint64_t open = 0;
    for (AgbPage *p in g_pages.objectEnumerator) open += (p.flags & AgbPersistent) != 0;
    if (open) return open;
    g_clear = 1;
    [saved_store() removeDataOfTypes:WKWebsiteDataStore.allWebsiteDataTypes modifiedSince:NSDate.distantPast
        completionHandler:^{ g_clear = 2; }];
    return 0;
}

/// Where the removal is. Reading the end of it makes it idle again.
uint64_t agb_browser_clearing(void) {
    uint64_t now = g_clear;
    if (now == 2) g_clear = 0;
    return now;
}

// For the other native files.
WKWebView *agb_page_web(uint64_t ident) { return ((AgbPage *)g_pages[@(ident)]).web; }
NSWindow *agb_window(uint64_t win) { return [g_windows objectForKey:@(win)]; }
BOOL agb_spin(BOOL *done, NSTimeInterval seconds) { return spin(done, seconds); }

/// Reads the main frame as it is now, `{page,title,html|text}` or `{error}`, and returns its size.
static uint64_t run_script(AgbPage *p, NSString *js) {
    if (!p) return agb_answer(nil);
    __block BOOL done = NO;
    __block id got = nil;
    [p.web callAsyncJavaScript:js arguments:@{} inFrame:nil inContentWorld:[WKContentWorld worldWithName:@"agterm"]
        completionHandler:^(id r, NSError *e) { got = r; done = YES; }];
    if (!spin(&done, 5)) got = @{ @"error" : @"the page did not answer after 5 seconds" };
    if (![got isKindOfClass:NSDictionary.class]) got = @{ @"error" : @"the page could not be read" };
    return agb_answer([NSJSONSerialization dataWithJSONObject:got options:0 error:nil]);
}

uint64_t agb_page_read(uint64_t ident, uint64_t visible) {
    return run_script(g_pages[@(ident)], [NSString stringWithFormat:@"return {page:location.href,title:document.title,%@}",
        visible ? @"text:document.body?document.body.innerText:''" : @"html:document.documentElement.outerHTML"]);
}

uint64_t agb_page_run(uint64_t ident, const uint8_t *js, size_t js_len) { return run_script(g_pages[@(ident)], str(js, js_len)); }

void agb_page_send(uint64_t ident, const uint8_t *js, size_t js_len) {
    AgbPage *p = g_pages[@(ident)];
    [p.web callAsyncJavaScript:str(js, js_len) arguments:@{} inFrame:nil inContentWorld:[WKContentWorld worldWithName:@"agterm"] completionHandler:nil];
}

// MARK: - files that a program named

/// What `path_look` finds, and why `path_open` does not read: change with `LI_*` in links.blood.
enum { kNothing = 0, kFile = 1, kFolder = 2, kOther = 3, kBarred = 4, kAway = 5, kLarge = 6, kFalse = 7, kOutside = 8, kClipped = 128 };
/// `VW_TAIL` in viewer.blood.
static const uint64_t kLogLines = 5000;

/// A program in a terminal names the paths below, so finding out about one must not mount a disk, wait for a server or
/// fetch a file. Every step of a path is compared with the mounted disks before anything asks it, and links are followed
/// here, one at a time: the system would follow one into an auto-mounted folder without a word.
typedef struct {
    /// May be read.
    BOOL ok;
    /// Not `ok`, and nobody knows in which folder.
    BOOL lost;
    /// The folder it is mounted in, if it is not `ok`: by its path and by the other path it may have; `st_ino` 0 for none.
    struct stat in[2];
} Mount;

typedef struct {
    struct statfs *all;
    Mount *each;
    int count;
} Mounts;

static BOOL mount_own(const struct statfs *f) { return (f->f_flags & MNT_LOCAL) && strcmp(f->f_fstypename, "autofs") != 0; }

/// The disk of the user's files is part of / under a second path: /Volumes and /System/Volumes/Data/Volumes are one folder.
static const char *kData = "/System/Volumes/Data";
static const char *short_path(const char *p) {
    size_t n = strlen(kData);
    return !strncmp(p, kData, n) && p[n] == '/' ? p + n : p;
}

/// Whether `path` is the folder `top` or in it.
static BOOL is_under(const char *path, const char *top) {
    path = short_path(path);
    top = short_path(top);
    size_t n = strlen(top);
    return !strncmp(path, top, n) && (!path[n] || path[n] == '/');
}

/// `agb_mount_test`.
static NSString *g_pretend;

/// `trusted`: a real path that somebody else than a program in a terminal chose, or nil. The disks it leads over may be read,
/// also those of another machine.
static Mounts mounts_now(NSString *trusted) {
    Mounts m = {0};
    int n = getfsstat(NULL, 0, MNT_NOWAIT);
    if (n <= 0) return m;
    // Another disk may come between the two calls.
    size_t room = (size_t)n + 16;
    m.all = calloc(room + 1, sizeof *m.all);
    m.each = calloc(room + 1, sizeof *m.each);
    if (!m.all || !m.each) return m;
    m.count = MAX(0, getfsstat(m.all, (int)(room * sizeof *m.all), MNT_NOWAIT));
    if (g_pretend) strlcpy(m.all[m.count++].f_mntonname, g_pretend.fileSystemRepresentation, sizeof m.all->f_mntonname);
    for (int i = 0; i < m.count; i++) m.each[i].ok = mount_own(&m.all[i]) || (trusted && is_under(trusted.fileSystemRepresentation, m.all[i].f_mntonname));
    for (int i = 0; i < m.count; i++) {
        if (m.each[i].ok) continue;
        // One inside another such disk is never reached, and asking for its folder would ask that disk.
        const char *on = m.all[i].f_mntonname;
        BOOL within = NO;
        for (int k = 0; k < m.count; k++) if (k != i && !m.each[k].ok && strcmp(short_path(on), short_path(m.all[k].f_mntonname)) != 0 && is_under(on, m.all[k].f_mntonname)) within = YES;
        if (within) continue;
        NSString *folder = str((const uint8_t *)on, strlen(on)).stringByDeletingLastPathComponent;
        if (!folder.length || lstat(folder.fileSystemRepresentation, &m.each[i].in[0]) != 0) {
            m.each[i].in[0].st_ino = 0;
            m.each[i].lost = YES;
        }
        // A disk on /opt is in / by one path and in /System/Volumes/Data by the other, and these are two folders.
        NSString *other = short_path(on) != on ? str((const uint8_t *)short_path(on), strlen(short_path(on))).stringByDeletingLastPathComponent
                                               : [@(kData) stringByAppendingString:folder];
        if (lstat(other.fileSystemRepresentation, &m.each[i].in[1]) != 0) m.each[i].in[1].st_ino = 0;
    }
    return m;
}

static void mounts_free(Mounts *m) { free(m->all); free(m->each); }

/// Whether a device is a disk that may be read. One that is not in the list is not.
static BOOL own_device(const Mounts *m, dev_t dev) {
    for (int i = 0; i < m->count; i++) if (m->all[i].f_fsid.val[0] == dev) return m->each[i].ok;
    return NO;
}

/// Whether two names are one to a disk that does not tell upper from lower case, nor the ways to write an accent. More names are
/// one here than on some disks, which only refuses more.
static BOOL same_name(NSString *a, NSString *b) {
    NSString *(^plain)(NSString *) = ^(NSString *s) {
        // Folding alone leaves a few letters as they are that a disk takes for others, such as U+1C80 for the Cyrillic ve.
        NSString *upper = s.decomposedStringWithCanonicalMapping.uppercaseString;
        return [upper stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil].decomposedStringWithCanonicalMapping;
    };
    return [plain(a) isEqualToString:plain(b)];
}

/// Whether another machine's disk is mounted as `name` in the folder `in`: even asking what it is would ask the server. By the
/// folder itself and not by its path, since one folder has several.
static BOOL foreign_mount(const Mounts *m, const struct stat *in, NSString *name) {
    for (int i = 0; i < m->count; i++) {
        if (m->each[i].ok) continue;
        BOOL here = m->each[i].lost;
        for (int k = 0; k < 2; k++) {
            const struct stat *at = &m->each[i].in[k];
            if (at->st_ino && at->st_ino == in->st_ino && at->st_dev == in->st_dev) here = YES;
        }
        const char *on = m->all[i].f_mntonname;
        if (here && same_name(str((const uint8_t *)on, strlen(on)).lastPathComponent, name)) return YES;
    }
    return NO;
}

/// Has the app believe that a disk of another machine is mounted at a folder. Tests only.
void agb_mount_test(const uint8_t *path, size_t path_len) { g_pretend = path_len ? str(path, path_len) : nil; }

/// Names in / that stand for something else than a folder: a file by its number on any disk, or another way to look up a path.
static BOOL magic_root(NSString *name) {
    for (NSString *m in @[ @".vol", @".file", @".nofollow", @".resolve" ]) if (same_name(name, m)) return YES;
    return NO;
}

static void fetch_again(int *was) { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, *was); }

static int fetch_nothing(void) {
    int was = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD);
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    return was;
}

/// To the end of the block this thread fetches no file and no folder that is not on this Mac: such a call fails instead.
#define OFFLINE __attribute__((cleanup(fetch_again), unused)) int fetches = fetch_nothing()

/// Where a walk did not go on, for a disk that may not be read or a folder not on this Mac: that place, and the whole path by
/// way of it, whose rest nobody looked at.
typedef struct { NSString *top, *path; } Halt;

static int halted(Halt *halt, int why, NSString *top, NSArray<NSString *> *rest) {
    if (halt) {
        halt->top = halt->path = top;
        for (NSString *name in rest.reverseObjectEnumerator) if (name.length && ![name isEqualToString:@"."]) halt->path = [halt->path stringByAppendingFormat:@"/%@", name];
    }
    return why;
}

/// The names in a path, the last one first. The slash is found as a character of its own: for `componentsSeparatedByString:` one
/// with a combining character behind it is another letter, and a mounted disk and the first name on it would be one name.
static NSArray<NSString *> *names_in(NSString *path) {
    return [path componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]].reverseObjectEnumerator.allObjects;
}

static BOOL rooted(NSString *path) { return path.length && [path characterAtIndex:0] == '/'; }

/// What is at `path`, behind its links. `real` is where that is, with no link left in it. Under `OFFLINE` only.
static int walk_to(NSString *path, const Mounts *m, NSString **real, struct stat *st, Halt *halt) {
    if (!rooted(path) || path.length > PATH_MAX) return kNothing;
    NSMutableArray<NSString *> *rest = [names_in(path) mutableCopy];
    NSString *at = @"";
    int links = 0;
    // The folder `at` is, for `foreign_mount`.
    struct stat here;
    BOOL known = NO;
    while (rest.count) {
        NSString *name = rest.lastObject;
        [rest removeLastObject];
        if (!name.length || [name isEqualToString:@"."]) continue;
        if ([name isEqualToString:@".."]) {
            at = at.length ? [at substringToIndex:[at rangeOfString:@"/" options:NSBackwardsSearch | NSLiteralSearch].location] : @"";
            known = NO;
            continue;
        }
        if (!at.length && magic_root(name)) return kBarred;
        NSString *next = [NSString stringWithFormat:@"%@/%@", at, name];
        const char *file = next.UTF8String;
        if (!file || strlen(file) >= PATH_MAX) return kNothing;
        if (!known && lstat(at.length ? at.UTF8String : "/", &here) != 0) return kNothing;
        known = YES;
        if (foreign_mount(m, &here, name)) return halted(halt, kBarred, next, rest);
        if (lstat(file, st) != 0) return errno == EDEADLK ? halted(halt, kAway, next, rest) : kNothing;
        if (!own_device(m, st->st_dev)) return halted(halt, kBarred, next, rest);
        if (S_ISLNK(st->st_mode)) {
            char to[PATH_MAX];
            ssize_t n = readlink(file, to, sizeof to - 1);
            if (n <= 0 || ++links > 32) return kNothing;
            to[n] = 0;
            NSString *target = [NSString stringWithUTF8String:to];
            if (!target) return kNothing;
            [rest addObjectsFromArray:names_in(target)];
            if (rooted(target)) { at = @""; known = NO; }
            continue;
        }
        // The system would refuse the next step, but `..` is taken here.
        if (!S_ISDIR(st->st_mode) && rest.count) return kNothing;
        // Looking into a folder of iCloud that is not on this Mac yet would fetch its list.
        if ((st->st_flags & SF_DATALESS) && rest.count) return halted(halt, kAway, next, rest);
        at = next;
        here = *st;
    }
    if (!at.length) at = @"/";
    if (lstat(at.UTF8String, st) != 0) return kNothing;
    if (real) *real = at;
    if (st->st_flags & SF_DATALESS) return halted(halt, kAway, at, @[]);
    if (S_ISDIR(st->st_mode)) return kFolder;
    return S_ISREG(st->st_mode) ? kFile : kOther;
}

static int walk(NSString *path, const Mounts *m, NSString **real, struct stat *st) { return walk_to(path, m, real, st, NULL); }

uint64_t agb_path_look(const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        OFFLINE;
        Mounts m = mounts_now(nil);
        struct stat st;
        int is = walk(str(path, path_len), &m, NULL, &st);
        mounts_free(&m);
        return (uint64_t)is;
    }
}

NSArray<NSString *> *agb_dirs_of(uint64_t shell);

/// The directory to go by when a program of the pane with this shell says that it is in `path`. A folder on a disk of this Mac
/// is taken at its word: 1. On any other disk a program of the pane has to be there by what the kernel says, and nothing asks
/// that disk: then the answer is the kernel's path. Where a link on that disk hides which folder is meant, it is that of the
/// program in the foreground. Otherwise 0.
uint64_t agb_dir_told(uint64_t shell, const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        OFFLINE;
        Mounts m = mounts_now(nil);
        struct stat st;
        Halt halt = {0};
        int is = walk_to(str(path, path_len), &m, NULL, &st, &halt);
        mounts_free(&m);
        agb_answer(nil);
        if (is == kFolder) return 1;
        if (!halt.path) return 0;
        NSArray<NSString *> *dirs = agb_dirs_of(shell);
        NSString *in = nil;
        // `fileSystemRepresentation` throws at a path that is too long.
        const char *said = short_path(halt.path.UTF8String);
        for (NSString *dir in dirs) if (!in && dir.length && same_name(@(short_path(dir.UTF8String)), @(said))) in = dir;
        if (!in && dirs.firstObject.length && is_under(short_path(dirs.firstObject.UTF8String), short_path(halt.top.UTF8String))) in = dirs.firstObject;
        // One byte is `/`, which is no disk to be told of, and would read as 1.
        return in.length < 2 ? 0 : agb_answer([in dataUsingEncoding:NSUTF8StringEncoding]);
    }
}

/// Opens the regular file at `path` for reading, on a disk that may be read, `trusted` as in `mounts_now`, and with its contents
/// there. `why` says why not. Under `OFFLINE` only.
static int open_own(NSString *path, uint64_t most, NSString *trusted, struct stat *st, int *why, NSString **where) {
    Mounts m = mounts_now(trusted);
    NSString *real = nil;
    *why = walk(path, &m, &real, st);
    if (where) *where = real;
    int fd = -1;
    if (*why == kFile) {
        // Between the look and now a link may have taken the place of a folder or of the file.
        fd = open(real.UTF8String, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY);
        if (fd < 0) *why = errno == EDEADLK ? kAway : kOther;
        else if (fstat(fd, st) != 0 || !S_ISREG(st->st_mode)) *why = kOther;
        else if (!own_device(&m, st->st_dev)) *why = kBarred;
        else if (st->st_flags & SF_DATALESS) *why = kAway;
        else if ((uint64_t)st->st_size > most) *why = kLarge;
        if (fd >= 0 && *why != kFile) { close(fd); fd = -1; }
    }
    mounts_free(&m);
    return fd;
}

static NSData *read_from(int fd, off_t start, size_t size) {
    NSMutableData *d = [NSMutableData dataWithLength:size];
    size_t have = 0;
    while (have < size) {
        ssize_t n = pread(fd, (uint8_t *)d.mutableBytes + have, size - have, start + (off_t)have);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        have += (size_t)n;
    }
    d.length = have;
    return d;
}

static BOOL good_text(const uint8_t *b, size_t n) {
    return !n || (!memchr(b, 0, n) && [[NSString alloc] initWithBytesNoCopy:(void *)b length:n encoding:NSUTF8StringEncoding freeWhenDone:NO]);
}

/// The end of a log as a page shows it, nil when that is no text. agterm's rules (`LogTail`): the line that the start cuts goes,
/// a letter that is still being written at the end does not count, nor do the zeros a log starts with after it was emptied under
/// its writer.
/// `lines` is how many of them the page shows. `clipped`: all there is to show is the end of one line.
static NSData *log_end(int fd, off_t size, uint64_t most, uint64_t lines, BOOL *clipped) {
    // One byte before them tells whether they start with a whole line.
    off_t start = MAX(0, size - (off_t)most - 1);
    BOOL cut = start > 0;
    NSData *d = read_from(fd, start, (size_t)(size - start));
    const uint8_t *b = d.bytes;
    size_t from = 0, to = d.length;
    const uint8_t *nl = cut && to ? memchr(b, '\n', to) : NULL;
    if (nl && nl + 1 < b + to) from = (size_t)(nl - b) + 1;
    else if (cut) {
        while (from < to && from < 3 && (b[from] & 0xC0) == 0x80) from++;
        *clipped = YES;
    }
    size_t zeros = from;
    while (zeros < to && !b[zeros]) zeros++;
    if (zeros < to) from = zeros;
    // Only what the page shows has to be text.
    size_t shown = to;
    for (uint64_t n = 0; shown > from; shown--) if (b[shown - 1] == '\n' && shown < to && ++n == lines) break;
    size_t end = to;
    for (int back = 1; back <= 3 && end - shown >= (size_t)back; back++) {
        uint8_t c = b[to - (size_t)back];
        if ((c & 0xC0) == 0x80) continue;
        if ((c >= 0xF0 && back < 4) || (c >= 0xE0 && c < 0xF0 && back < 3) || (c >= 0xC0 && c < 0xE0 && back < 2)) end = to - (size_t)back;
        break;
    }
    return good_text(b + shown, end - shown) ? [d subdataWithRange:NSMakeRange(from, end - from)] : nil;
}

/// Checks a file before a page shows it: that it is what its name says, by its contents, and at most `most` long. Keeps what it
/// read, for `agb_take`; a picture or a PDF also for `agb_page_load`. `form`: 0 text, 1 a picture, 2 a PDF, 3 a log of any length,
/// of which the last `most` bytes are read, 4 whatever is in the file. Returns 1 for a good one, else why not, and `kClipped`
/// with it for a log that `log_end` calls so. The length of what was read is in the bits from the eighth on. A clicked log shows
/// `kLogLines` lines.
uint64_t agb_path_open(const uint8_t *path, size_t path_len, uint64_t form, uint64_t most) {
    agb_answer(nil);
    @autoreleasepool {
        OFFLINE;
        struct stat st;
        int why = kNothing;
        int fd = open_own(str(path, path_len), form == 3 ? UINT64_MAX : most, nil, &st, &why, NULL);
        if (fd < 0) return (uint64_t)why;
        BOOL clipped = NO;
        NSData *d = form == 3 ? log_end(fd, st.st_size, most, kLogLines, &clipped) : read_from(fd, 0, (size_t)st.st_size);
        close(fd);
        if (form != 3 && d.length != (size_t)st.st_size) return kOther;
        BOOL good = d != nil;
        if (form == 0) good = good_text(d.bytes, d.length);
        if (form == 1) good = picture_kind(d) != nil;
        if (form == 2) good = is_pdf(d);
        if (!good) return kFalse;
        agb_answer(d);
        return kFile | (clipped ? kClipped : 0) | (uint64_t)d.length << 8;
    }
}

/// The folder of the file `first`, whose disk may be read: whoever named the file without a click chose it.
static NSString *trusted_folder(NSString *first, uint64_t clicked) {
    char at[PATH_MAX];
    return !clicked && realpath(first.stringByDeletingLastPathComponent.fileSystemRepresentation, at) ? str((const uint8_t *)at, strlen(at)) : nil;
}

uint64_t agb_path_real(const uint8_t *path, size_t path_len, uint64_t clicked) {
    agb_answer(nil);
    @autoreleasepool {
        OFFLINE;
        struct stat st;
        NSString *real = nil, *named = str(path, path_len);
        Mounts m = mounts_now(trusted_folder(named, clicked));
        BOOL is = walk(named, &m, &real, &st) == kFile && lstat(named.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode);
        mounts_free(&m);
        return agb_answer(is ? [real dataUsingEncoding:NSUTF8StringEncoding] : nil);
    }
}

/// Reads the markdown file at `path`, to which one opened from `origin` has a link. It must be in the folder of that file or
/// below it, both looked up to where they really are, and not in one that is / or the home folder. Whoever wrote the
/// page chose the path, so it is looked up as a clicked one is. `clicked`: a program in a terminal chose the folder too.
/// Answers as `agb_path_open` does.
uint64_t agb_path_beside(const uint8_t *origin, size_t origin_len, const uint8_t *path, size_t path_len, uint64_t clicked, uint64_t most) {
    agb_answer(nil);
    @autoreleasepool {
        OFFLINE;
        struct stat st;
        NSString *first = str(origin, origin_len), *from = nil, *real = nil;
        NSString *trusted = trusted_folder(first, clicked);
        Mounts m = mounts_now(trusted);
        int why = walk(first, &m, &from, &st);
        mounts_free(&m);
        if (why != kFile) return (uint64_t)why;
        NSString *root = from.stringByDeletingLastPathComponent;
        // By what they are, as one folder can have two paths.
        struct stat in, whole;
        if (stat(root.fileSystemRepresentation, &in) != 0) return kNothing;
        for (NSString *wide in @[ @"/", NSHomeDirectory() ])
            if (stat(wide.fileSystemRepresentation, &whole) == 0 && whole.st_dev == in.st_dev && whole.st_ino == in.st_ino) return kOutside;
        int fd = open_own(str(path, path_len), most, trusted, &st, &why, &real);
        // Where a file is that was not opened is nobody's business.
        if (real && !([real hasPrefix:[root stringByAppendingString:@"/"]] && [@[ @"md", @"markdown" ] containsObject:real.pathExtension.lowercaseString])) {
            if (fd >= 0) close(fd);
            return kOutside;
        }
        if (fd < 0) return (uint64_t)why;
        NSData *d = read_from(fd, 0, (size_t)st.st_size);
        close(fd);
        if (d.length != (size_t)st.st_size) return kOther;
        if (!good_text(d.bytes, d.length)) return kFalse;
        agb_answer(d);
        return kFile | (uint64_t)d.length << 8;
    }
}

static uint64_t mark_of(const struct stat *st) {
    uint64_t t = (uint64_t)st->st_mtimespec.tv_sec * 1000000000ull + (uint64_t)st->st_mtimespec.tv_nsec;
    return ((t * 31 + (uint64_t)st->st_size) * 31 + st->st_ino) | 1;
}

uint64_t agb_path_mark(const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        OFFLINE;
        struct stat st;
        int why = kNothing;
        int fd = open_own(str(path, path_len), UINT64_MAX, nil, &st, &why, NULL);
        if (fd < 0) return 0;
        close(fd);
        return mark_of(&st);
    }
}

/// Changes whenever the file does; 0 while there is no such file.
uint64_t agb_file_mark(const uint8_t *path, size_t path_len) {
    struct stat st;
    if (stat(str(path, path_len).fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return 0;
    return mark_of(&st);
}

/// The end of a log that a script named, of which the page shows `lines` lines. Answers as `agb_path_open` does.
uint64_t agb_file_tail(const uint8_t *path, size_t path_len, uint64_t most, uint64_t lines) {
    agb_answer(nil);
    @autoreleasepool {
        struct stat st;
        // One that is no file can keep the reader waiting.
        int fd = open(str(path, path_len).fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) return kNothing;
        BOOL file = fstat(fd, &st) == 0 && S_ISREG(st.st_mode), clipped = NO;
        NSData *d = file ? log_end(fd, st.st_size, most, lines, &clipped) : nil;
        close(fd);
        if (!d) return file ? kFalse : kOther;
        agb_answer(d);
        return kFile | (clipped ? kClipped : 0) | (uint64_t)d.length << 8;
    }
}

/// A picture inside `folder` as a `data:` address. Whoever wrote the page chose `path`, so it is looked up as a clicked
/// one is. `clicked`: a program in a terminal chose the folder too.
uint64_t agb_picture(const uint8_t *folder, size_t folder_len, const uint8_t *path, size_t path_len, uint64_t clicked, uint64_t most) {
    agb_answer(nil);
    @autoreleasepool {
        NSString *from = str(folder, folder_len), *dir = nil, *file = nil;
        NSString *want = [NSString stringWithFormat:@"%@/%@", from, str(path, path_len)];
        struct stat st;
        OFFLINE;
        char real[PATH_MAX];
        NSString *trusted = !clicked && realpath(from.fileSystemRepresentation, real) ? str((const uint8_t *)real, strlen(real)) : nil;
        Mounts m = mounts_now(trusted);
        BOOL inside = walk(from, &m, &dir, &st) == kFolder && walk(want, &m, &file, &st) == kFile &&
            [file hasPrefix:[dir isEqualToString:@"/"] ? dir : [dir stringByAppendingString:@"/"]];
        mounts_free(&m);
        if (!inside || ![@[ @"png", @"jpg", @"jpeg", @"gif", @"webp" ] containsObject:file.pathExtension.lowercaseString]) return 0;
        int why = kNothing;
        int fd = open_own(file, most > 64 ? (most - 64) / 4 * 3 : 0, trusted, &st, &why, NULL);
        if (fd < 0) return 0;
        NSData *d = read_from(fd, 0, (size_t)st.st_size);
        close(fd);
        NSString *kind = picture_kind(d);
        if (!kind) return 0;
        return agb_answer([[NSString stringWithFormat:@"data:image/%@;base64,%@", kind, [d base64EncodedStringWithOptions:0]] dataUsingEncoding:NSUTF8StringEncoding]);
    }
}

uint64_t agb_picture_size(const uint8_t *path, size_t path_len, uint64_t read) {
    @autoreleasepool {
        CGImageSourceRef from = NULL;
        // Only what pages show gets to the decoder, whatever the name says.
        if (read) {
            if (t_answer && picture_kind((__bridge NSData *)t_answer)) from = CGImageSourceCreateWithData(t_answer, NULL);
        } else {
            OFFLINE;
            NSString *file = str(path, path_len);
            int fd = open(file.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
            if (fd < 0) return 0;
            NSData *head = read_from(fd, 0, 12);
            close(fd);
            if (picture_kind(head)) from = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file], NULL);
        }
        if (!from) return 0;
        NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(from, 0, NULL));
        CFRelease(from);
        uint64_t w = [props[(id)kCGImagePropertyPixelWidth] unsignedIntValue], h = [props[(id)kCGImagePropertyPixelHeight] unsignedIntValue];
        int turned = [props[(id)kCGImagePropertyOrientation] intValue];
        return turned >= 5 && turned <= 8 ? h << 32 | w : w << 32 | h;
    }
}

uint64_t agb_page_snapshot(uint64_t ident, const uint8_t *path, size_t path_len) {
    AgbPage *p = g_pages[@(ident)];
    if (!p) return 0;
    __block BOOL done = NO, ok = NO;
    NSString *to = str(path, path_len);
    [p.web takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *image, NSError *e) {
        if (image) {
            // WebKit draws out of process, so the strip is captured apart and the page laid under it.
            NSImage *whole = [[NSImage alloc] initWithSize:p.box.bounds.size];
            [whole lockFocus];
            [image drawInRect:p.web.frame];
            if (p.strip) {
                NSBitmapImageRep *bar = [p.strip bitmapImageRepForCachingDisplayInRect:p.strip.bounds];
                [p.strip cacheDisplayInRect:p.strip.bounds toBitmapImageRep:bar];
                [[NSColor colorWithCGColor:p.box.layer.backgroundColor] setFill];
                NSRectFill(p.strip.frame);
                [bar drawInRect:p.strip.frame fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:NO hints:nil];
            }
            [whole unlockFocus];
            NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:whole.TIFFRepresentation];
            ok = [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:to atomically:YES];
        }
        done = YES;
    }];
    return spin(&done, 5) && ok;
}

// MARK: - pictures

static const size_t kPictureSide = 3072;

static CGImageRef picture_of_text(NSString *text, NSColor *ink) CF_RETURNS_RETAINED {
    NSAttributedString *line = [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName : [NSFont boldSystemFontOfSize:256], NSForegroundColorAttributeName : ink }];
    NSSize size = line.size;
    const CGFloat pad = 256 * 0.3;
    CGFloat scale = MIN(1, kPictureSide / MAX(size.width + 2 * pad, size.height + 2 * pad));
    size_t w = ceil((size.width + 2 * pad) * scale), h = ceil((size.height + 2 * pad) * scale);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space, (uint32_t)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!c) return NULL;
    CGContextScaleCTM(c, scale, scale);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
    [line drawAtPoint:NSMakePoint(pad, pad)];
    [NSGraphicsContext restoreGraphicsState];
    CGImageRef out = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return out;
}

/// Decodes a file (kind 0) or draws a line of text in `color` (kind 1) and answers with its pixels. `out`
/// gets the pixels' width and height and the picture's own. With `tile`, a small picture is repeated an
/// odd number of times in one, which leaves the middle and every edge where they were.
uint64_t agb_picture_load(uint64_t kind, const uint8_t *source, size_t source_len, const uint8_t *color, size_t color_len,
                          uint64_t tile, uint64_t *out, size_t cap) {
    agb_answer(nil);
    if (cap < 4) return 0;
    CGImageRef image = NULL;
    size_t own_w = 0, own_h = 0;
    if (kind == 1) {
        NSString *hex = str(color, color_len);
        if (![hex hasPrefix:@"#"]) hex = [@"#" stringByAppendingString:hex];
        image = picture_of_text(str(source, source_len), ns_color(hex, NSColor.whiteColor));
    } else {
        NSURL *url = [NSURL fileURLWithPath:str(source, source_len)];
        CGImageSourceRef from = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        if (!from) return 0;
        NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(from, 0, NULL));
        own_w = [props[(id)kCGImagePropertyPixelWidth] unsignedLongValue];
        own_h = [props[(id)kCGImagePropertyPixelHeight] unsignedLongValue];
        if ([props[(id)kCGImagePropertyOrientation] intValue] >= 5) { size_t t = own_w; own_w = own_h; own_h = t; }
        NSDictionary *how = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES, (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
                               (id)kCGImageSourceThumbnailMaxPixelSize : @(kPictureSide) };
        image = CGImageSourceCreateThumbnailAtIndex(from, 0, (__bridge CFDictionaryRef)how);
        CFRelease(from);
    }
    if (!image) return 0;
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    if (own_w == 0 || own_h == 0) { own_w = w; own_h = h; }
    size_t across = 1, down = 1;
    if (tile) {
        while (w * across < 256) across += 2;
        while (h * down < 256) down += 2;
    }
    size_t full_w = w * across, full_h = h * down;
    NSMutableData *pixels = [NSMutableData dataWithLength:full_w * full_h * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(pixels.mutableBytes, full_w, full_h, 8, full_w * 4, space, (uint32_t)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!c) { CGImageRelease(image); return 0; }
    for (size_t y = 0; y < down; y++)
        for (size_t x = 0; x < across; x++) CGContextDrawImage(c, CGRectMake(x * w, y * h, w, h), image);
    CGContextRelease(c);
    CGImageRelease(image);
    uint8_t *p = pixels.mutableBytes;
    for (size_t i = 0; i < full_w * full_h; i++, p += 4) {
        unsigned a = p[3];
        if (a == 0 || a == 255) continue;
        for (int k = 0; k < 3; k++) p[k] = (uint8_t)MIN(255u, (p[k] * 255u + a / 2) / a);
    }
    out[0] = full_w; out[1] = full_h; out[2] = own_w * across; out[3] = own_h * down;
    return agb_answer(pixels);
}

// MARK: - windows

/// x, y from the display's top left, width, height, display, zoomed, full screen, minimized.
uint64_t agb_window_state(uint64_t win, int64_t *out, size_t cap) {
    NSWindow *w = [g_windows objectForKey:@(win)];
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

/// `display` below 0 keeps the window's own. 0 no such window, 1 done, 2 no such display.
uint64_t agb_window_move(uint64_t win, int64_t x, int64_t y, int64_t display) {
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w) return 0;
    NSArray<NSScreen *> *screens = NSScreen.screens;
    if (display >= (int64_t)screens.count) return 2;
    NSScreen *s = display >= 0 ? screens[display] : (w.screen ?: screens.firstObject);
    if (!s) return 2;
    NSRect v = s.visibleFrame, f = w.frame;
    const CGFloat strip = 80;
    CGFloat left = MIN(MAX(s.frame.origin.x + x, NSMinX(v) - f.size.width + strip), NSMaxX(v) - strip);
    CGFloat top = MIN(MAX(NSMaxY(s.frame) - y, NSMinY(v) + strip), NSMaxY(v));
    [w setFrameTopLeftPoint:NSMakePoint(left, top)];
    return 1;
}

/// AppKit's own text for a window's frame. Nothing for a full-screen window, whose frame is the screen's.
uint64_t agb_window_frame(uint64_t win) {
    NSWindow *w = [g_windows objectForKey:@(win)];
    BOOL none = !w || (w.styleMask & NSWindowStyleMaskFullScreen);
    return agb_answer(none ? nil : [w.stringWithSavedFrame dataUsingEncoding:NSUTF8StringEncoding]);
}

/// Puts a window where `agb_window_frame` found it. When that display is gone or changed AppKit picks the nearest
/// place, which may have the title bar off the screen, so the limits of a move apply too.
uint64_t agb_window_reframe(uint64_t win, const uint8_t *frame, size_t frame_len) {
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w || frame_len == 0) return 0;
    [w setFrameFromString:str(frame, frame_len)];
    int64_t at[8];
    return agb_window_state(win, at, 8) && agb_window_move(win, at[0], at[1], -1) == 1;
}

/// What System Settings has for a double click on a title bar. The key is missing until the user changes it, and the
/// default is to zoom. "Fill" zooms too, the nearest that a window can be told.
static void title_double(NSWindow *w) {
    if (w.styleMask & NSWindowStyleMaskFullScreen) return;
    NSString *what = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
    if ([what isEqualToString:@"Minimize"]) [w performMiniaturize:nil];
    else if (![what isEqualToString:@"None"]) [w zoom:nil];
}

/// `op`: 0 zoom, 1 full screen, 2 minimize, 3 restore, 4 raise, 5 what a double click on the title bar does.
uint64_t agb_window_do(uint64_t win, uint64_t op) {
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w) return 0;
    switch (op) {
        case 0: [w zoom:nil]; break;
        case 1: [w toggleFullScreen:nil]; break;
        case 2: [w miniaturize:nil]; break;
        case 3: [w deminiaturize:nil]; break;
        case 4: [w makeKeyAndOrderFront:nil]; break;
        case 5: title_double(w); break;
        default: return 0;
    }
    return 1;
}

// MARK: - the title bar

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
@interface AgbBar : NSObject
@property(weak) NSWindow *window;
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
    if (!full && self.mode != 0 && w.toolbar) {
        self.toolbar = w.toolbar;
        [self put:nil];
    } else if (!full && self.mode == 0 && !w.toolbar && self.toolbar) {
        [self put:self.toolbar];
    }
    BOOL bare = self.mode == 2 && !full;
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

/// `mode`: 0 the bar of a window with a toolbar, 1 the lower one without, 2 that one with no buttons. 0 no such window.
uint64_t agb_window_bar(uint64_t win, uint64_t mode) {
    static const char key;
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w) return 0;
    AgbBar *bar = objc_getAssociatedObject(w, &key);
    if (!bar) {
        bar = [AgbBar new];
        bar.window = w;
        objc_setAssociatedObject(w, &key, bar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (NSNotificationName name in @[NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification])
            [NSNotificationCenter.defaultCenter addObserver:bar selector:@selector(again:) name:name object:w];
    }
    bar.mode = mode;
    [bar apply];
    return 1;
}

/// A window that shows the desktop without a material, and how it was before.
@interface AgbSheer : NSObject
@property(weak) NSWindow *window;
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
    static const char key;
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w || w.windowNumber <= 0) return 0;
    AgbSheer *sheer = objc_getAssociatedObject(w, &key);
    if (!sheer) {
        sheer = [AgbSheer new];
        sheer.window = w;
        sheer.opaque = w.opaque;
        sheer.color = w.backgroundColor;
        objc_setAssociatedObject(w, &key, sheer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (NSNotificationName name in @[NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification])
            [NSNotificationCenter.defaultCenter addObserver:sheer selector:@selector(again:) name:name object:w];
    }
    sheer.blur = MIN(blur, 100);
    [sheer apply];
    return 1;
}

// MARK: - what is dropped, and the clipboard of a test run

/// Where a window takes what is dropped, kept on the view that draws its terminals.
@interface AgbDrops : NSObject
@property uint64_t win, host, wake;
@property(strong) NSData *areas;
/// Whether the drag over the window has a folder, and whether the app was told that it is over a place for folders.
@property BOOL folders, hangs;
@property NSPoint hung;
@end

@implementation AgbDrops
@end

static char kDrops;

/// No bar of the app is higher.
static const CGFloat kDoubleBand = 80;

/// Files, links, text, a picture: what a drag has to offer for one of these to be of use here.
static NSArray<NSPasteboardType> *dragged_types(void) {
    return @[ NSPasteboardTypeFileURL, NSPasteboardTypeURL, NSPasteboardTypeString, NSPasteboardTypePNG, NSPasteboardTypeTIFF ];
}

/// The picture on the pasteboard as PNG, within the limits that the library has for the clipboard.
static NSData *dragged_picture(NSPasteboard *board, BOOL *large) {
    @try {
        NSData *png = [board dataForType:NSPasteboardTypePNG];
        if (!png.length) {
            NSData *tiff = [board dataForType:NSPasteboardTypeTIFF];
            if (!tiff.length) return nil;
            NSBitmapImageRep *rep = tiff.length <= 128u << 20 ? [NSBitmapImageRep imageRepWithData:tiff] : nil;
            *large = tiff.length > 128u << 20 || rep.pixelsWide > 16384 || rep.pixelsHigh > 16384 || (uint64_t)rep.pixelsWide * (uint64_t)rep.pixelsHigh > 64u << 20;
            if (*large) return nil;
            png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        }
        *large = png.length > 64u << 20;
        return *large ? nil : png;
    } @catch (NSException *e) {
        return nil;
    }
}

/// The first of links, text and a picture that the pasteboard has. A link is a path or a web address.
static NSDictionary *dragged(NSPasteboard *board) {
    NSMutableArray<NSString *> *links = [NSMutableArray new];
    for (NSURL *url in [board readObjectsForClasses:@[ NSURL.class ] options:nil]) {
        NSString *link = url.isFileURL ? url.filePathURL.path : url.absoluteString;
        if (link.length) [links addObject:link];
    }
    if (links.count) return @{ @"links" : links };
    NSString *text = [board stringForType:NSPasteboardTypeString];
    if (text.length) return @{ @"text" : text };
    BOOL large = NO;
    g_dropped = dragged_picture(board, &large);
    return large ? @{ @"large" : @YES } : g_dropped.length ? @{ @"picture" : @YES } : nil;
}

uint64_t agb_drop_picture(void) {
    uint64_t n = agb_answer(g_dropped);
    g_dropped = nil;
    return n;
}

static BOOL dragged_folders(NSPasteboard *board) {
    for (NSURL *url in [board readObjectsForClasses:@[ NSURL.class ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }]) {
        BOOL folder = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:url.path isDirectory:&folder] && folder) return YES;
    }
    return NO;
}

/// Tells the app where a drag hangs over its place for folders, or that it is there no more.
static void drag_hangs(AgbDrops *d, BOOL there, NSPoint at) {
    if (there ? d.hangs && NSEqualPoints(at, d.hung) : !d.hangs) return;
    d.hangs = there;
    d.hung = at;
    post(d.host, d.wake, @{ @"kind" : @"hang", @"win" : @(d.win), @"there" : @(there), @"x" : @(at.x), @"y" : @(at.y) });
}

/// The point of the drag from the view's top left, and what is taken there: 0 nothing, 1 anything, 2 folders.
static int drop_at(NSView *view, id<NSDraggingInfo> drag, NSPoint *at) {
    AgbDrops *d = objc_getAssociatedObject(view, &kDrops);
    NSPoint p = [view convertPoint:drag.draggingLocation fromView:nil];
    if (!view.isFlipped) p.y = view.bounds.size.height - p.y;
    *at = p;
    const float *a = d.areas.bytes;
    for (size_t i = 0; i + 5 <= d.areas.length / sizeof(float); i += 5) {
        if (p.x >= a[i] && p.x <= a[i] + a[i + 2] && p.y >= a[i + 1] && p.y <= a[i + 1] + a[i + 3]) return (int)a[i + 4];
    }
    return 0;
}

/// The view that draws the terminals belongs to Blood's window library, which has no file drops, so its class gets
/// the methods of a drop target here. AppKit offers a drag to a page first when the page is on top.
static void teach_drops(Class c) {
    NSDragOperation (^over)(NSView *, id<NSDraggingInfo>) = ^NSDragOperation(NSView *view, id<NSDraggingInfo> drag) {
        NSPoint at;
        BOOL some = [drag.draggingPasteboard availableTypeFromArray:dragged_types()] != nil;
        AgbDrops *d = objc_getAssociatedObject(view, &kDrops);
        int takes = drop_at(view, drag, &at);
        BOOL hangs = takes == 2 && d.folders;
        drag_hangs(d, hangs, at);
        return hangs || (takes == 1 && some) ? NSDragOperationCopy : NSDragOperationNone;
    };
    // The files are looked at once for a drag: `over` runs with each move of the mouse.
    NSDragOperation (^enter)(NSView *, id<NSDraggingInfo>) = ^NSDragOperation(NSView *view, id<NSDraggingInfo> drag) {
        AgbDrops *d = objc_getAssociatedObject(view, &kDrops);
        d.folders = dragged_folders(drag.draggingPasteboard);
        return over(view, drag);
    };
    void (^leave)(NSView *, id<NSDraggingInfo>) = ^(NSView *view, id<NSDraggingInfo> drag) {
        drag_hangs(objc_getAssociatedObject(view, &kDrops), NO, NSZeroPoint);
    };
    BOOL (^take)(NSView *, id<NSDraggingInfo>) = ^BOOL(NSView *view, id<NSDraggingInfo> drag) {
        NSPoint at;
        AgbDrops *d = objc_getAssociatedObject(view, &kDrops);
        int takes = drop_at(view, drag, &at);
        NSDictionary *what = takes == 1 || (takes == 2 && d.folders) ? dragged(drag.draggingPasteboard) : nil;
        if (!what) {
            drag_hangs(d, NO, at);
            return NO;
        }
        // The drop itself ends it.
        d.hangs = NO;
        NSMutableDictionary *event = [@{ @"kind" : @"drop", @"win" : @(d.win), @"x" : @(at.x), @"y" : @(at.y) } mutableCopy];
        [event addEntriesFromDictionary:what];
        post(d.host, d.wake, event);
        return YES;
    };
    NSString *answers = [NSString stringWithFormat:@"%s@:@", @encode(NSDragOperation)];
    class_addMethod(c, @selector(draggingEntered:), imp_implementationWithBlock(enter), answers.UTF8String);
    class_addMethod(c, @selector(draggingUpdated:), imp_implementationWithBlock(over), answers.UTF8String);
    class_addMethod(c, @selector(draggingExited:), imp_implementationWithBlock(leave), "v@:@");
    NSString *says = [NSString stringWithFormat:@"%s@:@", @encode(BOOL)];
    class_addMethod(c, @selector(performDragOperation:), imp_implementationWithBlock(take), says.UTF8String);
}

/// Tells the app of a double click near the top of its window, which may be one on the title bar. AppKit does nothing with
/// it there: the app's view fills the window, also under the bar, and no view of a title bar gets the click.
static void watch_double_clicks(void) {
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown handler:^NSEvent *(NSEvent *e) {
        NSWindow *w = e.clickCount == 2 ? e.window : nil;
        NSView *view = w && [g_windows.objectEnumerator.allObjects containsObject:w] ? shell_view(w) : nil;
        AgbDrops *d = view ? objc_getAssociatedObject(view, &kDrops) : nil;
        if (!d || w.attachedSheet) return e;
        NSPoint p = [view convertPoint:e.locationInWindow fromView:nil];
        if (!view.isFlipped) p.y = view.bounds.size.height - p.y;
        // The window's own three buttons lie over the bar.
        NSView *hit = [w.contentView.superview hitTest:e.locationInWindow];
        if (p.y < 0 || p.y > kDoubleBand || [hit isKindOfClass:NSControl.class]) return e;
        post(d.host, d.wake, @{ @"kind" : @"double", @"win" : @(d.win), @"x" : @(p.x), @"y" : @(p.y) });
        return e;
    }];
}

void agb_drops(uint64_t win, uint64_t host, uint64_t wake, const float *areas, size_t count) {
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w) return;
    NSView *view = shell_view(w);
    AgbDrops *d = objc_getAssociatedObject(view, &kDrops);
    if (!d) {
        static Class taught;
        if (!taught) watch_double_clicks();
        if (taught != view.class) teach_drops(taught = view.class);
        d = [AgbDrops new];
        objc_setAssociatedObject(view, &kDrops, d, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [view registerForDraggedTypes:dragged_types()];
    }
    d.win = win; d.host = host; d.wake = wake;
    d.areas = [NSData dataWithBytes:areas length:count * sizeof(float)];
}

/// The two things the methods above ask of a drag.
@interface AgbTestDrag : NSObject
@property(strong) NSPasteboard *draggingPasteboard;
@property NSPoint draggingLocation;
@property(weak) NSWindow *window;
@end

// WebKit asks for more.
@implementation AgbTestDrag
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (id)draggingSource { return nil; }
- (NSWindow *)draggingDestinationWindow { return self.window; }
- (NSPoint)draggedImageLocation { return self.draggingLocation; }
- (NSInteger)numberOfValidItemsForDrop { return (NSInteger)self.draggingPasteboard.pasteboardItems.count; }
- (void)setNumberOfValidItemsForDrop:(NSInteger)n {}
- (NSDraggingFormation)draggingFormation { return NSDraggingFormationDefault; }
- (void)setDraggingFormation:(NSDraggingFormation)f {}
- (BOOL)animatesToDestination { return NO; }
- (void)setAnimatesToDestination:(BOOL)on {}
- (NSSpringLoadingHighlight)springLoadingHighlight { return NSSpringLoadingHighlightNone; }
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)o forView:(NSView *)v classes:(NSArray<Class> *)c
                            searchOptions:(NSDictionary<NSPasteboardReadingOptionKey, id> *)s usingBlock:(void (^)(NSDraggingItem *, NSInteger, BOOL *))b {}
- (void)slideDraggedImageTo:(NSPoint)p {}
- (NSArray<NSString *> *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)u { return nil; }
- (NSImage *)draggedImage { return nil; }
- (void)resetSpringLoading {}
@end

/// Puts things on a pasteboard, each with the letter in front that says what it is.
static void put_things(NSPasteboard *board, NSString *things) {
    [board clearContents];
    NSMutableArray<id<NSPasteboardWriting>> *items = [NSMutableArray new];
    for (NSString *thing in [things componentsSeparatedByString:@"\0"]) {
        if (thing.length < 2) continue;
        NSString *rest = [thing substringFromIndex:1];
        switch ([thing characterAtIndex:0]) {
            case 'f': [items addObject:[NSURL fileURLWithPath:rest]]; break;
            case 'u': [items addObject:[NSURL URLWithString:rest]]; break;
            case 't': [items addObject:rest]; break;
            case 'i': [items addObject:[[NSImage alloc] initWithContentsOfFile:rest]]; break;
        }
    }
    [board writeObjects:items];
}

static NSPasteboard *g_board;

static void drop_board(void) { [g_board releaseGlobally]; }

void agb_own_clipboard(void) {
    if (g_board) return;
    g_board = [NSPasteboard pasteboardWithUniqueName];
    atexit(drop_board);
    Method m = class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard));
    method_setImplementation(m, imp_implementationWithBlock(^NSPasteboard *(id self) { return g_board; }));
}

uint64_t agb_clip_test(const uint8_t *things, size_t things_len) {
    agb_answer(nil);
    if (!g_board) return 0;
    if (things_len) {
        put_things(g_board, str(things, things_len));
        return 0;
    }
    return agb_answer([[g_board stringForType:NSPasteboardTypeString] dataUsingEncoding:NSUTF8StringEncoding]);
}

uint64_t agb_drop_test(uint64_t win, double x, double y, uint64_t hold, const uint8_t *things, size_t things_len) {
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w) return 0;
    NSView<NSDraggingDestination> *view = (id)shell_view(w);
    AgbTestDrag *drag = [AgbTestDrag new];
    drag.window = w;
    drag.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
    put_things(drag.draggingPasteboard, str(things, things_len));
    drag.draggingLocation = [view convertPoint:NSMakePoint(x, view.isFlipped ? y : view.bounds.size.height - y) toView:nil];
    // A page in front gets it, as from AppKit. One behind a floating overlay leaves it to the app's view.
    for (AgbPage *p in g_pages.objectEnumerator) {
        if (p.box.window == w && !p.box.hidden && !p.box.lid && NSPointInRect([p.web convertPoint:drag.draggingLocation fromView:nil], p.web.bounds)) view = (id)p.web;
    }
    id<NSDraggingInfo> info = (id)drag;
    BOOL took = [view draggingEntered:info] == NSDragOperationCopy;
    if (!hold) took = took && [view performDragOperation:info];
    if (!took) [view draggingExited:info];
    // The process of a page reads it later.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [drag.draggingPasteboard releaseGlobally]; });
    return took;
}

// MARK: - menus and dialogs

/// The window through which a choice wakes the app.
static uint64_t g_menu_host, g_menu_wake;
static NSMenu *g_dock;

/// The target of one item: the Dock names no sender, so each has its own.
@interface AgbPick : NSObject
@property(copy) NSString *menu;
/// What the row stands for, which the app gave with it. Its place in the menu may be another one by now.
@property(copy) NSString *act;
@property BOOL off;
/// The row is off also while this directory is not there.
@property(copy) NSString *dir;
@property BOOL gone;
@property(copy) NSString *key;
- (void)chosen:(id)sender;
@end

@implementation AgbPick
- (BOOL)validateMenuItem:(NSMenuItem *)item { return !self.off && !self.gone; }
- (void)chosen:(id)sender {
    post(g_menu_host, g_menu_wake, @{ @"kind" : @"menu", @"menu" : self.menu, @"act" : self.act ?: @"" });
}
@end

static BOOL is_own(NSMenuItem *item) { return [item.representedObject isKindOfClass:AgbPick.class]; }

/// Whether a stock row has this key now.
static BOOL stock_has(NSString *key, NSEventModifierFlags mods) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray)
        for (NSMenuItem *item in top.submenu.itemArray) {
            NSString *has = item.keyEquivalent;
            if (is_own(item) || !has.length || ![has.lowercaseString isEqualToString:key.lowercaseString]) continue;
            // An upper case letter means Shift too.
            NSEventModifierFlags held = item.keyEquivalentModifierMask | ([has isEqualToString:has.lowercaseString] ? 0 : NSEventModifierFlagShift);
            if (held == mods) return YES;
        }
    return NO;
}

/// Shows the keys of the app's own rows and leaves them to the app, which gives them to its palettes, prompts and
/// shells first. A menu that took them would act over all of that. The stock rows keep theirs.
@interface AgbMenu : NSMenu <NSMenuDelegate>
@end

/// While the bar looks for a key, no menu shows any, nor does a submenu that AppKit fills for it.
static BOOL g_asked;

@implementation AgbMenu {
    BOOL _open;
}

- (instancetype)initWithTitle:(NSString *)title {
    if ((self = [super initWithTitle:title])) self.delegate = self;
    return self;
}

- (void)show_keys:(BOOL)show {
    for (NSMenuItem *item in self.itemArray) {
        if (!is_own(item)) continue;
        NSString *key = show ? ((AgbPick *)item.representedObject).key ?: @"" : @"";
        if (key.length && stock_has(key, item.keyEquivalentModifierMask)) key = @"";
        if (![item.keyEquivalent isEqualToString:key]) item.keyEquivalent = key;
    }
}

/// Of two rows with one key AppKit empties one for good, and Window > Close changes its own with the window in front.
/// So own rows have their keys only while the menu is open, and none that a stock row has then.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (g_asked) return;
    [self show_keys:YES];
    for (NSMenuItem *item in self.itemArray) {
        if (!is_own(item)) continue;
        AgbPick *pick = item.representedObject;
        if (pick.off || !pick.dir.length) continue;
        BOOL dir = NO;
        pick.gone = ![NSFileManager.defaultManager fileExistsAtPath:pick.dir isDirectory:&dir] || !dir;
        item.enabled = !pick.gone;
    }
}

- (void)menuWillOpen:(NSMenu *)menu { _open = YES; }

- (void)menuDidClose:(NSMenu *)menu {
    _open = NO;
    [self show_keys:NO];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (g_asked) return NO;
    g_asked = YES;
    [self show_keys:NO];
    BOOL took = [super performKeyEquivalent:event];
    [self show_keys:_open];
    g_asked = NO;
    return took;
}
@end

static NSEventModifierFlags menu_mods(uint64_t mods) {
    return (mods & 1 ? NSEventModifierFlagControl : 0) | (mods & 2 ? NSEventModifierFlagOption : 0) | (mods & 4 ? NSEventModifierFlagShift : 0) |
           (mods & 8 ? NSEventModifierFlagCommand : 0);
}

/// The items of `rows` from `*at` on that are at least `depth` deep.
static NSArray<NSMenuItem *> *menu_items(NSString *menu, NSArray<NSDictionary *> *rows, NSUInteger *at, NSUInteger depth) {
    NSMutableArray<NSMenuItem *> *out = [NSMutableArray new];
    while (*at < rows.count && [rows[*at][@"depth"] unsignedIntegerValue] >= depth) {
        NSDictionary *row = rows[*at];
        AgbPick *target = [AgbPick new];
        target.menu = menu;
        target.act = row[@"act"];
        (*at)++;
        NSString *title = row[@"title"], *sub = row[@"sub"];
        NSMenuItem *item;
        if (!title.length) item = NSMenuItem.separatorItem;
        else if ([row[@"head"] boolValue]) item = [NSMenuItem sectionHeaderWithTitle:title];
        else {
            item = [[NSMenuItem alloc] initWithTitle:title action:@selector(chosen:) keyEquivalent:@""];
            target.key = row[@"key"];
            target.dir = row[@"dir"];
            // `show_keys:` puts the key there.
            item.keyEquivalentModifierMask = menu_mods([row[@"mods"] unsignedLongLongValue]);
            // AppKit would put another key in its place on some keyboards, and this one is only for show.
            item.allowsAutomaticKeyEquivalentLocalization = NO;
            item.target = target;
            target.off = [row[@"off"] boolValue];
            item.enabled = !target.off;
            item.state = [row[@"on"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
            if (sub.length) {
                if (@available(macOS 14.4, *)) item.subtitle = sub;
                else item.title = [NSString stringWithFormat:@"%@ — %@", title, sub];
            }
        }
        item.representedObject = target;
        if ([row[@"opens"] boolValue]) {
            item.action = nil;
            item.target = nil;
            item.submenu = [[AgbMenu alloc] initWithTitle:title];
            item.submenu.autoenablesItems = NO;
            for (NSMenuItem *below in menu_items(menu, rows, at, depth + 1)) [item.submenu addItem:below];
        }
        [out addObject:item];
    }
    return out;
}

/// The item of the bar over the menu `title`, made where that menu belongs when there is none.
static NSMenuItem *menu_top(NSString *title) {
    NSMenu *bar = NSApp.mainMenu;
    if (!bar.numberOfItems) return nil;
    if ([title isEqualToString:@"App"]) return bar.itemArray.firstObject;
    NSInteger window = -1;
    for (NSMenuItem *item in bar.itemArray) {
        if ([item.submenu.title isEqualToString:title]) return item;
        if (item.submenu == NSApp.windowsMenu) window = [bar indexOfItem:item];
    }
    NSMenuItem *top = [NSMenuItem new];
    if ([title isEqualToString:@"File"]) [bar insertItem:top atIndex:1];
    else if (![title isEqualToString:@"Help"] && window >= 0) [bar insertItem:top atIndex:window];
    else [bar addItem:top];
    return top;
}

void agb_menu(const uint8_t *title, size_t title_len, uint64_t host, uint64_t wake, const uint8_t *rows, size_t rows_len) {
    g_menu_host = host;
    g_menu_wake = wake;
    NSString *name = str(title, title_len);
    NSArray<NSDictionary *> *list = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:rows length:rows_len] options:0 error:nil];
    if (![list isKindOfClass:NSArray.class]) return;
    BOOL dock = [name isEqualToString:@"Dock"];
    NSMenuItem *top = dock ? nil : menu_top(name);
    if (!dock && !top) return;
    NSMenu *old = top.submenu;
    AgbMenu *menu = [old isKindOfClass:AgbMenu.class] ? (AgbMenu *)old : [[AgbMenu alloc] initWithTitle:old.title ?: name];
    NSMutableArray<NSMenuItem *> *stock = [NSMutableArray new];
    for (NSMenuItem *item in old.itemArray) if (!is_own(item)) [stock addObject:item];
    // The stock rows need AppKit to look at them, for "Exit Full Screen" too. It would turn on every row with a submenu.
    menu.autoenablesItems = stock.count > 0;
    [old removeAllItems];
    NSUInteger at = 0;
    for (NSMenuItem *item in menu_items(name, list, &at, 0)) [menu addItem:item];
    if (stock.count && !stock.firstObject.separatorItem) {
        NSMenuItem *rule = NSMenuItem.separatorItem;
        rule.representedObject = [AgbPick new];
        [menu addItem:rule];
    }
    for (NSMenuItem *item in stock) [menu addItem:item];
    if (dock) { g_dock = menu; return; }
    top.submenu = menu;
    // AppKit puts its search field into this one.
    if ([name isEqualToString:@"Help"]) NSApp.helpMenu = menu;
}

/// The menu `title` of the bar, or the Dock's.
static NSMenu *menu_named(NSString *title) {
    if ([title isEqualToString:@"Dock"]) return g_dock;
    if ([title isEqualToString:@"App"]) return NSApp.mainMenu.itemArray.firstObject.submenu;
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) if ([top.submenu.title isEqualToString:title]) return top.submenu;
    return nil;
}

uint64_t agb_menu_test(const uint8_t *menu, size_t menu_len, const uint8_t *item, size_t item_len) {
    NSMenu *in = menu_named(str(menu, menu_len));
    NSArray<NSString *> *way = [str(item, item_len) componentsSeparatedByString:@"\n"];
    for (NSUInteger i = 0; i < way.count; i++) {
        // As when it opens.
        if ([in isKindOfClass:AgbMenu.class]) { [in.delegate menuNeedsUpdate:in]; [in.delegate menuDidClose:in]; }
        [in update];
        NSInteger at = [in indexOfItemWithTitle:way[i]];
        if (!in || at < 0 || ![in itemAtIndex:at].enabled) return 0;
        if (i + 1 < way.count) { in = [in itemAtIndex:at].submenu; continue; }
        if ([in itemAtIndex:at].submenu) return 0;
        [in performActionForItemAtIndex:at];
        return 1;
    }
    return 0;
}

static NSArray *menu_said(NSMenu *menu) {
    NSMutableArray *out = [NSMutableArray new];
    // As when it opens.
    if ([menu isKindOfClass:AgbMenu.class]) [menu.delegate menuNeedsUpdate:menu];
    [menu update];
    for (NSMenuItem *item in menu.itemArray) {
        if (item.hidden || item.alternate) continue;
        if (item.separatorItem) { [out addObject:@{}]; continue; }
        NSMutableDictionary *row = [@{ @"title" : item.title } mutableCopy];
        if (!item.enabled) row[@"off"] = @YES;
        if (item.state == NSControlStateValueOn) row[@"on"] = @YES;
        if (item.keyEquivalent.length) {
            NSEventModifierFlags f = item.keyEquivalentModifierMask;
            row[@"key"] = [NSString stringWithFormat:@"%@%@%@%@%@", f & NSEventModifierFlagControl ? @"⌃" : @"", f & NSEventModifierFlagOption ? @"⌥" : @"",
                                                     f & NSEventModifierFlagShift ? @"⇧" : @"", f & NSEventModifierFlagCommand ? @"⌘" : @"", item.keyEquivalent];
        }
        if (@available(macOS 14.4, *)) if (item.subtitle.length) row[@"sub"] = item.subtitle;
        if (item.submenu) row[@"rows"] = menu_said(item.submenu);
        [out addObject:row];
    }
    if ([menu isKindOfClass:AgbMenu.class]) [menu.delegate menuDidClose:menu];
    return out;
}

uint64_t agb_menu_read(void) {
    NSMutableArray *all = [NSMutableArray new];
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) if (top.submenu) [all addObject:@{ @"menu" : top.submenu.title, @"rows" : menu_said(top.submenu) }];
    if (g_dock) [all addObject:@{ @"menu" : @"Dock", @"rows" : menu_said(g_dock) }];
    return agb_answer([NSJSONSerialization dataWithJSONObject:all options:0 error:nil]);
}

uint64_t agb_menu_takes(const uint8_t *key, size_t key_len, uint64_t mods) {
    NSString *k = str(key, key_len);
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:menu_mods(mods) timestamp:0 windowNumber:0 context:nil
                                    characters:k charactersIgnoringModifiers:k isARepeat:NO keyCode:0xFFFF];
    return [NSApp.mainMenu performKeyEquivalent:event];
}

void agb_activate(void) {
    [NSApp unhide:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

/// What the window library's delegate leaves out: the Dock's menu, files given by Finder, the Dock or `open -a`, and links to
/// a session from other apps.
@interface UiAppDelegate : NSObject
@end

@interface UiAppDelegate (Agb)
@end

@implementation UiAppDelegate (Agb)
- (NSMenu *)applicationDockMenu:(NSApplication *)app {
    // The Dock shows it while the app may make the next one, which would free this one with its items.
    static NSMenu *shown;
    return shown = g_dock;
}

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSURL *url in urls) if (url.fileURL && url.path) [paths addObject:url.path];
    // At launch they come before the app has a window, and wait in the queue for it.
    if (paths.count) post(g_menu_host, g_menu_wake, @{ @"kind" : @"open", @"paths" : paths });
    // Of several only the last could stay on screen.
    NSString *link = nil;
    for (NSURL *url in urls) if ([url.scheme.lowercaseString isEqual:@"agterm"]) link = url.absoluteString;
    if (link) post(g_menu_host, g_menu_wake, @{ @"kind" : @"link", @"link" : link });
}
@end

void agb_open_test(const uint8_t *paths, size_t paths_len) {
    NSMutableArray<NSURL *> *urls = [NSMutableArray new];
    for (NSString *path in [str(paths, paths_len) componentsSeparatedByString:@"\n"]) {
        NSURL *url = [path hasPrefix:@"/"] ? [NSURL fileURLWithPath:path] : [NSURL URLWithString:path];
        if (path.length && url) [urls addObject:url];
    }
    [(id<NSApplicationDelegate>)NSApp.delegate application:NSApp openURLs:urls];
}

void agb_folder(uint64_t win, const uint8_t *from, size_t from_len, const uint8_t *place, size_t place_len, const uint8_t *message, size_t message_len) {
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w || w.attachedSheet) return;
    NSString *to = str(place, place_len);
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.allowsMultipleSelection = NO;
    panel.directoryURL = [NSURL fileURLWithPath:str(from, from_len) isDirectory:YES];
    panel.prompt = @"Open";
    panel.message = str(message, message_len);
    [panel beginSheetModalForWindow:w completionHandler:^(NSModalResponse pressed) {
        NSString *path = panel.URL.path;
        if (pressed == NSModalResponseOK && path) post(g_menu_host, g_menu_wake, @{ @"kind" : @"folder", @"win" : @(win), @"place" : to, @"path" : path });
    }];
}

/// A dialog whose text can be selected, and scrolls when it is long: AppKit's own one grows past the screen.
static NSAlert *alert_with(BOOL warning, NSString *title, NSString *text, NSArray<NSString *> *more) {
    static const CGFloat kWidth = 460, kMaxHeight = 340;
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = warning ? NSAlertStyleWarning : NSAlertStyleInformational;
    alert.messageText = title;
    NSScrollView *scroll = [NSTextView scrollableTextView];
    NSTextView *view = scroll.documentView;
    view.editable = NO;
    view.drawsBackground = scroll.drawsBackground = NO;
    view.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    view.textColor = NSColor.labelColor;
    view.string = text;
    scroll.frame = NSMakeRect(0, 0, kWidth, kMaxHeight);
    [view.layoutManager ensureLayoutForTextContainer:view.textContainer];
    CGFloat height = [view.layoutManager usedRectForTextContainer:view.textContainer].size.height + 2 * view.textContainerInset.height;
    scroll.frame = NSMakeRect(0, 0, kWidth, MIN(ceil(height), kMaxHeight));
    alert.accessoryView = scroll;
    [alert addButtonWithTitle:@"OK"];
    for (NSString *button in more) if (button.length) [alert addButtonWithTitle:button];
    return alert;
}

void agb_alert(uint64_t win, uint64_t warning, const uint8_t *title, size_t title_len, const uint8_t *text, size_t text_len, const uint8_t *more, size_t more_len) {
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w) return;
    NSAlert *alert = alert_with(warning, str(title, title_len), str(text, text_len), [str(more, more_len) componentsSeparatedByString:@"\n"]);
    [alert beginSheetModalForWindow:w completionHandler:^(NSModalResponse pressed) {
        if (pressed > NSAlertFirstButtonReturn) post(g_menu_host, g_menu_wake, @{ @"kind" : @"alert", @"button" : @(pressed - NSAlertFirstButtonReturn) });
    }];
}

static NSView *alert_label(NSView *in, NSString *text) {
    for (NSView *v in in.subviews) {
        if ([v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue isEqual:text]) return v;
        NSView *found = alert_label(v, text);
        if (found) return found;
    }
    return nil;
}

/// A dialog with Install and Later and a checked box for each of `options`. AppKit puts what is narrower than the dialog at
/// its left edge, under the icon, so the boxes are moved to where the text begins, which is known only once it is laid out.
static NSAlert *welcome_with(NSString *title, NSString *text, NSArray<NSString *> *options, NSMutableArray<NSButton *> *boxes) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = text;
    [alert addButtonWithTitle:@"Install"];
    [alert addButtonWithTitle:@"Later"];
    NSStackView *stack = [NSStackView new];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 4;
    for (NSString *option in options) {
        NSButton *box = [NSButton checkboxWithTitle:option target:nil action:nil];
        box.state = NSControlStateValueOn;
        [boxes addObject:box];
        [stack addArrangedSubview:box];
    }
    stack.frame = (NSRect){ NSZeroPoint, stack.fittingSize };
    NSView *room = [[NSView alloc] initWithFrame:stack.frame];
    [room addSubview:stack];
    alert.accessoryView = room;
    [alert layout];
    NSView *content = alert.window.contentView, *label = alert_label(content, title);
    if (label) {
        CGFloat at = [label convertPoint:NSZeroPoint toView:content].x + label.alignmentRectInsets.left;
        CGFloat indent = at - [room convertPoint:NSZeroPoint toView:content].x;
        if (indent > 0) {
            [stack setFrameOrigin:NSMakePoint(indent, 0)];
            [room setFrameSize:NSMakeSize(indent + stack.frame.size.width, room.frame.size.height)];
            [alert layout];
        }
    }
    return alert;
}

uint64_t agb_welcome(uint64_t win, const uint8_t *title, size_t title_len, const uint8_t *text, size_t text_len, const uint8_t *options, size_t options_len) {
    NSWindow *w = [g_windows objectForKey:@(win)];
    if (!w) return 0;
    NSMutableArray<NSButton *> *boxes = [NSMutableArray new];
    NSAlert *alert = welcome_with(str(title, title_len), str(text, text_len), [str(options, options_len) componentsSeparatedByString:@"\n"], boxes);
    [alert beginSheetModalForWindow:w completionHandler:^(NSModalResponse pressed) {
        uint64_t picked = 0;
        if (pressed == NSAlertFirstButtonReturn) for (NSUInteger i = 0; i < boxes.count; i++) if (boxes[i].state == NSControlStateValueOn) picked |= 1ull << i;
        post(g_menu_host, g_menu_wake, @{ @"kind" : @"welcome", @"picked" : @(picked) });
    }];
    return 1;
}

// MARK: - notifications and sounds

/// macOS shows no banner of the app in front unless the center's delegate asks for it. That delegate belongs to
/// Blood's desktop library, which has no such answer, so it gets one here, before the library installs it.
void agb_banners(void) {
    Class c = NSClassFromString(@"BloodDesktopNotifDelegate");
    if (!c) return;
    SEL sel = @selector(userNotificationCenter:willPresentNotification:withCompletionHandler:);
    IMP imp = imp_implementationWithBlock(^(id me, UNUserNotificationCenter *center, UNNotification *note, void (^done)(UNNotificationPresentationOptions)) {
        done(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList | UNNotificationPresentationOptionSound);
    });
    class_addMethod(c, sel, imp, "v@:@@@?");
}

static _Atomic uint64_t g_allowed;
static uint64_t g_badge;
/// Notifications that wait for the user's answer to macOS's question, by name.
static NSMutableDictionary<NSString *, UNNotificationRequest *> *g_waiting;
static BOOL g_asking;

/// Only an app bundle has a notification center: asking for one elsewhere raises.
static UNUserNotificationCenter *note_center(void) {
    NSBundle *b = NSBundle.mainBundle;
    if (!b.bundleIdentifier.length || [b.bundleURL.pathExtension caseInsensitiveCompare:@"app"] != NSOrderedSame) return nil;
    return UNUserNotificationCenter.currentNotificationCenter;
}

/// Keeps what macOS allows. A count from before it did shows once it does.
static void note_answer(UNUserNotificationCenter *center, UNNotificationSettings *settings) {
    UNAuthorizationStatus s = settings.authorizationStatus;
    uint64_t now = s == UNAuthorizationStatusDenied ? 2 : s == UNAuthorizationStatusNotDetermined ? 0 : 1;
    if (atomic_exchange(&g_allowed, now) == now || now != 1) return;
    dispatch_async(dispatch_get_main_queue(), ^{ if (g_badge) [center setBadgeCount:(NSInteger)g_badge withCompletionHandler:nil]; });
}

/// Asks the user once, and posts what waited for the answer. macOS answers by itself every time after that.
static void note_ask(UNUserNotificationCenter *center) {
    if (g_asking) return;
    g_asking = YES;
    [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionBadge | UNAuthorizationOptionSound completionHandler:^(BOOL granted, NSError *error) {
        [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
            note_answer(center, settings);
            dispatch_async(dispatch_get_main_queue(), ^{
                g_asking = NO;
                if (granted) for (UNNotificationRequest *r in g_waiting.allValues) [center addNotificationRequest:r withCompletionHandler:nil];
                [g_waiting removeAllObjects];
            });
        }];
    }];
}

/// What macOS says about this app's notifications: 0 it was not asked yet, 1 allowed, 2 refused. The answer is asked
/// for each time and waited for up to `wait_ms`; without a wait it is the last one.
uint64_t agb_notes_allowed(uint64_t wait_ms) {
    UNUserNotificationCenter *center = note_center();
    if (!center) return 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        note_answer(center, settings);
        dispatch_semaphore_signal(done);
    }];
    if (wait_ms) dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait_ms * NSEC_PER_MSEC)));
    return atomic_load(&g_allowed);
}

/// Posts a notification with a system sound, or with none. Returns 0 outside an app bundle.
uint64_t agb_note(const uint8_t *title, size_t title_len, const uint8_t *body, size_t body_len, const uint8_t *name, size_t name_len, const uint8_t *sound, size_t sound_len) {
    UNUserNotificationCenter *center = note_center();
    if (!center) return 0;
    UNMutableNotificationContent *content = [UNMutableNotificationContent new];
    content.title = str(title, title_len);
    content.body = str(body, body_len);
    NSString *play = str(sound, sound_len), *key = str(name, name_len);
    if ([play isEqualToString:@"default"] || [play isEqualToString:@"beep"]) content.sound = UNNotificationSound.defaultSound;
    else if (play.length) content.sound = [UNNotificationSound soundNamed:[play containsString:@"."] ? play : [play stringByAppendingString:@".aiff"]];
    if (!key.length) key = NSUUID.UUID.UUIDString;
    UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:key content:content trigger:nil];
    if (atomic_load(&g_allowed) == 1) { [center addNotificationRequest:request withCompletionHandler:nil]; return 1; }
    if (!g_waiting) g_waiting = [NSMutableDictionary new];
    if (g_waiting.count < 64 || g_waiting[key]) g_waiting[key] = request;
    note_ask(center);
    return 1;
}

/// Takes back a notification that still waits for the user's answer.
void agb_note_drop(const uint8_t *name, size_t name_len) { [g_waiting removeObjectForKey:str(name, name_len)]; }

/// The number on the Dock icon. It outlives the process, so with `quitting` the call waits until macOS has it.
void agb_badge(uint64_t count, uint64_t quitting) {
    UNUserNotificationCenter *center = note_center();
    if (!center) return;
    g_badge = count;
    if (count && atomic_load(&g_allowed) != 1) { note_ask(center); return; }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [center setBadgeCount:(NSInteger)count withCompletionHandler:^(NSError *error) { dispatch_semaphore_signal(done); }];
    if (quitting) dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC));
}

/// Bounces the Dock icon once, or with `on` until the app is in front. In front it does nothing.
void agb_bounce(uint64_t on) { [NSApp requestUserAttention:on ? NSCriticalRequest : NSInformationalRequest]; }

/// Opens this app's page in System Settings ▸ Notifications.
void agb_notes_settings(void) {
    NSString *at = [@"x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" stringByAppendingString:NSBundle.mainBundle.bundleIdentifier ?: @""];
    NSURL *url = [NSURL URLWithString:at];
    if (url) [NSWorkspace.sharedWorkspace openURL:url];
}

/// The menu bar takes its keys before the app sees them. Full screen is the app's own action, whose key can be another
/// one or stand for something else. Globe-F stays with the menu: no line of `keymap.conf` can name it.
void agb_menu_keys(void) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray)
        for (NSMenuItem *item in top.submenu.itemArray)
            if (item.action == @selector(toggleFullScreen:) && (item.keyEquivalentModifierMask & NSEventModifierFlagCommand)) item.keyEquivalent = @"";
}

/// The window library knows the function keys up to F12 and leaves out the rest, F13 to F20. This puts a press of one in
/// its queue as the library would, under the code AppKit has for it. A page with the keyboard keeps its keys.
void agb_function_keys(void) {
    Method next = class_getInstanceMethod(object_getClass(NSApp), @selector(nextEventMatchingMask:untilDate:inMode:dequeue:));
    if (!next) return;
    typedef NSEvent *(*Next)(id, SEL, NSEventMask, NSDate *, NSRunLoopMode, BOOL);
    static Next was;
    if (was) return;
    was = (Next)method_getImplementation(next);
    method_setImplementation(next, imp_implementationWithBlock(^NSEvent *(NSApplication *app, NSEventMask mask, NSDate *until, NSRunLoopMode mode, BOOL take) {
        NSEvent *e = was(app, @selector(nextEventMatchingMask:untilDate:inMode:dequeue:), mask, until, mode, take);
        if (!e || !take || e.type != NSEventTypeKeyDown || ![mode isEqualToString:NSDefaultRunLoopMode]) return e;
        static const unsigned short codes[] = { kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20 };
        for (int i = 0; i < 8; i++) {
            if (codes[i] != e.keyCode) continue;
            NSView *view = e.window ? shell_view(e.window) : nil;
            AgbDrops *d = view ? objc_getAssociatedObject(view, &kDrops) : nil;
            NSResponder *first = e.window.firstResponder;
            if (!d || (first != e.window && first != view)) return e;
            NSEventModifierFlags f = e.modifierFlags;
            uint64_t held = (f & NSEventModifierFlagCommand ? 1 : 0) | (f & NSEventModifierFlagShift ? 2 : 0) | (f & NSEventModifierFlagOption ? 4 : 0) |
                (f & NSEventModifierFlagControl ? 8 : 0) | (e.isARepeat ? 16 : 0);
            blood_ui_post_event(d.host, 7, held, NSF13FunctionKey + i, e.keyCode);
        }
        return e;
    }));
}

/// Playing the first sound of a process can take most of a second, so it never happens on the UI thread.
uint64_t agb_sound(const uint8_t *name, size_t name_len, uint64_t play) {
    static dispatch_queue_t queue;
    static NSString *last;
    static NSTimeInterval last_at;
    if (!queue) queue = dispatch_queue_create("agterm-blood.sound", DISPATCH_QUEUE_SERIAL);
    NSString *want = str(name, name_len);
    BOOL beep = [want isEqualToString:@"default"] || [want isEqualToString:@"beep"];
    NSSound *sound = beep ? nil : [NSSound soundNamed:want];
    if (!beep && !sound) return 0;
    if (!play) return 1;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if ([want isEqualToString:last] && now - last_at < 0.2) return 1;
    last = want;
    last_at = now;
    dispatch_async(queue, ^{
        if (beep) { NSBeep(); return; }
        [sound stop];
        [sound play];
    });
    return 1;
}

/// Whether the user typed or clicked in a page of the window since the last call.
uint64_t agb_page_used(uint64_t win) {
    NSWindow *w = agb_window(win);
    if (!w || g_used != w) return 0;
    g_used = nil;
    return 1;
}

/// 1 when the user asked macOS for less transparency. The app asks at every turn, so it is read anew only on a change.
uint64_t agb_reduced(void) {
    static dispatch_once_t once;
    static BOOL reduced;
    dispatch_once(&once, ^{
        NSWorkspace *space = NSWorkspace.sharedWorkspace;
        reduced = space.accessibilityDisplayShouldReduceTransparency;
        [space.notificationCenter addObserverForName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil
                                               queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            (void)n;
            reduced = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency;
            end_wait();
        }];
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
    end_wait();
}
- (void)read {
    NSString *best = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    g_dark = [best isEqualToString:NSAppearanceNameDarkAqua];
}
@end

/// 1 while the system's appearance is dark: only the windows have an appearance of their own here, never the app. Asked at
/// every turn, read anew on a change.
uint64_t agb_dark(void) {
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
    NSApp.appearance = want ? [NSAppearance appearanceNamed:want == 1 ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua] : nil;
}

/// The installed font families whose regular face has letters of one width, by name, one to a line. Reading the traits of
/// a descriptor loads no font.
uint64_t agb_fonts(void) {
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

uint64_t agb_still(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }
