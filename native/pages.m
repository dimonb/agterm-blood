// Web pages over a session, as one, or in the sidebar: their views, what they load, where they may go, and what they ask.
#import "agb.h"
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>

uint64_t agb_page_do(uint64_t ident, uint64_t op);

static NSMutableDictionary<NSNumber *, id> *g_pages;
static NSMutableDictionary<NSNumber *, void (^)(id, NSString *)> *g_replies;
static uint64_t g_next_reply = 1;

/// Where persistent pages keep their logins. A hidden test run has its own, so it cannot touch the user's.
static WKWebsiteDataStore *saved_store(void) {
    if (!agb_hidden()) return WKWebsiteDataStore.defaultDataStore;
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

/// With what `agb_calls_script` adds.
static NSString *const kRequestScript = @"Object.defineProperty(window,'agterm',{value:Object.freeze({"
    "request:(cmd,o={})=>webkit.messageHandlers.agterm.postMessage({cmd,target:o.target,args:o.args||{}}),...%@})})";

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
/// Command-Return is the page's own key.
@property(nonatomic) BOOL submits;
/// Tab leaves the page, and calls this.
@property(nonatomic, copy) void (^onTab)(void);
/// The key of the switch in the strip, in a document without the app's script: a picture or a PDF.
@property(nonatomic, copy) void (^onSwitch)(void);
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
/// Control-Tab goes to the page first, once its document is there.
@property(nonatomic) BOOL lends;
/// Control is down, as the page was told.
@property(nonatomic) BOOL control;
@end

/// The window of the page the user pressed a key or the mouse in last, until `agb_page_used` is asked about it.
static __weak NSWindow *g_used;

/// The page that was lent Control-Tab and may still give it back, and whether Control is up again. WebKit answers late and does
/// not say for which press, so the loan ends with whatever else the user does.
static __weak AgbWebView *g_lent;
static BOOL g_let_go;
/// A press of this loan is on its way to the switcher.
static BOOL g_returned;

static void end_loan(void) { g_lent = nil; g_let_go = g_returned = NO; }

/// A menu, another window and another app take the release of Control.
static void watch_loans(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSNotificationName name in @[ NSMenuDidBeginTrackingNotification, NSWindowDidResignKeyNotification, NSApplicationDidResignActiveNotification ])
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) { end_loan(); }];
    });
}

@implementation AgbWebView
// A page's script could read the contents of a dropped or pasted file, where a terminal gets no more than its path. So no page
// gets one from WebKit, but for drops on a page opened with `--file-drops`.
- (BOOL)takes:(NSPasteboard *)board {
    return self.onFiles && (agb_has_files(board) || (![board availableTypeFromArray:@[ NSPasteboardTypeString ]] &&
                                                 [board availableTypeFromArray:@[ NSPasteboardTypePNG, NSPasteboardTypeTIFF ]]));
}
- (BOOL)refusesDrag:(NSPasteboard *)board { return agb_has_promises(board) || (!self.leavesDrops && agb_has_files(board)); }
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
    NSPoint p = agb_from_top(self, [self convertPoint:drag.draggingLocation fromView:nil]);
    // In the page's own pixels.
    return self.onFiles(drag.draggingPasteboard, YES, NSMakePoint(p.x / self.pageZoom, p.y / self.pageZoom));
}
/// Whether a paste of `board` ends here: the page takes the files as paths, or nothing of them.
- (BOOL)keepsPaste:(NSPasteboard *)board {
    if ([self takes:board]) { self.onFiles(board, NO, NSZeroPoint); return YES; }
    if (!agb_has_files(board) && !agb_has_promises(board)) return NO;
    if (!agb_hidden()) NSBeep();
    return YES;
}
- (void)paste:(id)sender { if (![self keepsPaste:NSPasteboard.generalPasteboard]) [super paste:sender]; }
- (void)pasteAsPlainText:(id)sender { if (![self keepsPaste:NSPasteboard.generalPasteboard]) [super pasteAsPlainText:sender]; }
- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)board {
    if ([self takes:board]) return self.onFiles(board, NO, NSZeroPoint);
    return !agb_has_files(board) && !agb_has_promises(board) && [super readSelectionFromPasteboard:board];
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
    self.control = NO;
    if (self.onFocus && !self.placing) self.onFocus();
    return YES;
}
- (BOOL)resignFirstResponder {
    if (g_lent == self) end_loan();
    return [super resignFirstResponder];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return self.quiet || [super acceptsFirstMouse:event]; }
/// Whether the press goes to the page first. It comes back as `selectNextKeyView:` when the page has no use for it.
- (BOOL)lent:(NSEvent *)event {
    if (event.keyCode != kVK_Tab || !(event.modifierFlags & NSEventModifierFlagControl)) {
        if (g_lent == self && !event.isARepeat) end_loan();
        return NO;
    }
    if (!self.lends || (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption))) return NO;
    if (!agb_holds_keys(self) || self.isHiddenOrHasHiddenAncestor) return NO;
    // One that is held since before the page had the keyboard is not its own.
    if (event.isARepeat && self.pressed != kVK_Tab) return NO;
    self.pressed = kVK_Tab;
    self.control = YES;
    if (!event.isARepeat || g_lent != self) { end_loan(); g_lent = self; }
    return YES;
}
- (void)givesBack:(BOOL)backward {
    if (g_lent != self || !agb_holds_keys(self)) return;
    BOOL up = g_let_go;
    blood_ui_post_event(self.host, AGB_EV_KEY, AGB_CONTROL | (backward ? AGB_SHIFT : 0), NSTabCharacter, kVK_Tab);
    if (!up) { g_returned = YES; return; }
    // The switcher goes on to its session, as it would have at the release. A second answer would only go back from there.
    end_loan();
    blood_ui_post_event(self.host, AGB_EV_HELD, 0, 0, 0);
}
// macOS has these for Control-Tab, and WebKit sends them here for a press that the page left.
- (void)selectNextKeyView:(id)sender { if (self.lends) [self givesBack:NO]; else [self.window selectNextKeyView:sender]; }
- (void)selectPreviousKeyView:(id)sender { if (self.lends) [self givesBack:YES]; else [self.window selectPreviousKeyView:sender]; }
/// Control went down or up while the page has the keyboard.
- (void)heldNow:(uint64_t)held {
    BOOL down = (held & AGB_CONTROL) != 0, loan = g_lent == self;
    if (!down && loan) {
        if (g_returned) { end_loan(); blood_ui_post_event(self.host, AGB_EV_HELD, 0, 0, 0); }
        else g_let_go = YES;
    }
    if (down == self.control) return;
    self.control = down;
    NSEventModifierFlags flags = (held & AGB_COMMAND ? NSEventModifierFlagCommand : 0) | (held & AGB_SHIFT ? NSEventModifierFlagShift : 0) |
        (held & AGB_OPTION ? NSEventModifierFlagOption : 0) | (down ? NSEventModifierFlagControl : 0);
    [self flagsChanged:[NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:self.window.windowNumber context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:kVK_Control]];
}
// Control-Tab opens the switcher of recent sessions from a page too.
- (BOOL)switches:(NSEvent *)event {
    if (event.keyCode != kVK_Tab || !(event.modifierFlags & NSEventModifierFlagControl)) return NO;
    if (!agb_holds_keys(self)) return NO;
    if (!event.isARepeat) { self.pressed = -1; end_loan(); }
    // Command or Option held with it change nothing.
    agb_press(self.host, agb_held(event) & (AGB_CONTROL | AGB_SHIFT | AGB_REPEAT), NSTabCharacter, event);
    return YES;
}
// The app's own shortcuts keep working while the page has the keyboard; editing ones stay with the page.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([self lent:event]) return [super performKeyEquivalent:event];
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
    BOOL pastes = (mods & NSEventModifierFlagCommand) && ([key isEqualToString:@"v"] || [event.characters.lowercaseString isEqualToString:@"v"]) && agb_holds_keys(self);
    if (pastes && (agb_has_files(NSPasteboard.generalPasteboard) || [self takes:NSPasteboard.generalPasteboard])) {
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
    BOOL submit = self.submits && (mods & ~(NSEventModifierFlagCapsLock | NSEventModifierFlagNumericPad)) == NSEventModifierFlagCommand &&
        (code == NSCarriageReturnCharacter || code == NSEnterCharacter) && agb_holds_keys(self);
    if ((mods & NSEventModifierFlagCommand) && !line && !edit && !cancel && !submit) {
        if (!agb_holds_keys(self)) return NO;
        if ([NSApp.mainMenu performKeyEquivalent:event]) return YES;
        // The library reads its keys before AppKit does, so one that comes back from a page is put in its queue.
        NSString *base = [event charactersByApplyingModifiers:0].lowercaseString;
        BOOL named = code < 32 || code == NSDeleteCharacter || code >= 0xF700;
        if (code == NSEnterCharacter) code = NSCarriageReturnCharacter;
        agb_press(self.host, agb_held(event), named || !base.length ? code : [base characterAtIndex:0], event);
        return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)keyDown:(NSEvent *)event {
    g_used = self.window;
    if ([self lent:event]) { [super keyDown:event]; return; }
    if ([self switches:event]) return;
    // A Tab or Esc that went down in the switcher may still be held when the page gets the keyboard.
    if (!event.isARepeat) self.pressed = event.keyCode;
    else if ((event.keyCode == kVK_Tab || event.keyCode == kVK_Escape) && self.pressed != event.keyCode) return;
    if (self.cancels && event.isARepeat && event.keyCode == kVK_Escape) return;
    self.refused = NO;
    // Only Find and the filter of a list are typed into in such a page, and Tab has no place to go from either.
    if (self.onTab && event.keyCode == kVK_Tab && !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption))) {
        if (!event.isARepeat) self.onTab();
        return;
    }
    if (self.onSwitch && !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift))) {
        NSString *typed = event.charactersIgnoringModifiers.lowercaseString;
        // By the key where the layout has no Latin letters, as in the tree.
        if (![typed isEqualToString:@"d"] && !(event.keyCode == kVK_ANSI_D && typed.length && [typed characterAtIndex:0] >= 0x370)) { [super keyDown:event]; return; }
        if (!event.isARepeat) self.onSwitch();
        return;
    }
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

/// The ground of a page. What the app draws over a page shows through a hole in it, since views lie above all of its drawing.
@interface AgbBox : NSView
/// Each hole: x, y, width, height and radius, from the top left of the box, and 1 when it takes every click, else 0.
@property(nonatomic, strong) NSData *holes;
/// Dims a page that lies behind a floating overlay and leaves every click and drop to the app's own view.
@property(nonatomic, strong) NSView *lid;
@property(nonatomic, weak) NSView *shell;
@end

/// A button of a page's strip, with the hand over it, or the arrow while it is dimmed. AppKit asks a view for its pointer also
/// where another one covers it.
@interface AgbStripButton : NSButton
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

/// The arrow for a pointer that leaves a page. The app may want another one there, and sets it only when that changes.
static void set_arrow(NSView *shell) {
    [NSCursor.arrowCursor set];
    [shell.window invalidateCursorRectsForView:shell];
}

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
/// Whether something lies over a part of the box: all of it behind a floating overlay, else what shows through a hole.
- (BOOL)covers:(NSRect)part {
    for (size_t i = 0; i < self.count; i++) if (NSIntersectsRect(part, [self hole:i])) return YES;
    return self.lid != nil;
}
/// The pointer left the web view, where WebKit would leave it as it was. A button of the strip has set its own by now, unless
/// something covers a part of it, and so has the app behind a floating overlay and in the hole of a message or a HUD: this comes
/// also where something covers the edge.
- (void)mouseExited:(NSEvent *)event {
    // `leave_pointer` has seen to a page that is gone or covered.
    if (self.lid || self.hidden || !self.window) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    for (size_t i = 0; i < self.count; i++) if ([self at:i][5] == 0 && NSPointInRect(p, [self hole:i])) return;
    NSView *hit = [self hitTest:[self.superview convertPoint:event.locationInWindow fromView:nil]];
    // Over the strip the app wants no pointer, though a field of its own may lie below.
    if (![hit isKindOfClass:AgbStripButton.class] || [self covers:[self convertRect:hit.bounds fromView:hit]]) set_arrow(hit ? nil : self.shell);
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

@implementation AgbStripButton
- (void)resetCursorRects {
    NSView *box = self;
    while (box && ![box isKindOfClass:AgbBox.class]) box = box.superview;
    if ([(AgbBox *)box covers:[self convertRect:self.bounds toView:box]]) return;
    [self addCursorRect:self.bounds cursor:self.enabled ? NSCursor.pointingHandCursor : NSCursor.arrowCursor];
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
@property uint64_t flags;
@property(strong) AgbBox *box;
/// The ground and the ink that the next document brings, nil once it has.
@property(strong) NSArray<NSColor *> *look;
@property(strong) NSView *strip;
@property(strong) NSTextField *label, *source;
@property(strong) NSButton *back, *forward;
/// Of a Files page: between a file and its changes, and what they are compared with.
@property(strong) NSButton *changes;
@property(strong) NSTextField *compared;
/// The branch on show: alone, or as the way to the other worktrees `trees`.
@property(strong) NSTextField *alone;
@property(strong) NSButton *branch;
@property(copy) NSString *branchName;
@property(copy) NSArray<NSDictionary *> *trees;
@property(strong) AgbWebView *web;
// `file` is the one the page was opened with, none for a web address.
@property(strong) NSURL *home, *grant, *file;
// The address of the document on screen. `web.URL` is that of a load still to come, and a page can start one that
// never does. Within the site shown it is taken at once, since a document can change its own address too.
@property(strong) NSURL *shown;
/// Whether the document on screen is one that the app itself loaded. Of a page of another Mac only that one can ask its Mac.
@property BOOL given;
/// Whether that document is the page's own, not a text that the app put in its place.
@property BOOL own;
/// Whether the last load has come to its end. What the page itself loads later is no part of that.
@property BOOL ended;
/// Whether it ended because the page went where it may not. The page can still go somewhere else then.
@property BOOL refused;
/// Whether the document on screen may send events: it came with the last load, or stayed when that was broken off. One that is about
/// to be replaced may not.
@property BOOL fresh;
/// How many events the page may send now, and when that was so.
@property double room;
@property CFTimeInterval roomed;
/// Of a review: its frame has loaded, in which it shows an HTML page. Nothing in there goes anywhere after that.
@property BOOL framed;
/// The request that the next files answer, and which one it is. While `saving`, the app saves a picture for it.
@property(copy) void (^files)(id, NSString *);
@property uint64_t turn;
@property BOOL saving;
@end

static void emit(AgbPage *page, NSString *kind, NSDictionary *more) {
    NSMutableDictionary *e = [@{ @"page" : @(page.ident), @"kind" : kind } mutableCopy];
    [e addEntriesFromDictionary:more ?: @{}];
    agb_post(page.host, page.wake, e);
}

/// What a page watches of its web view.
static NSArray<NSString *> *watched(void) { return @[ @"title", @"URL", @"canGoBack", @"canGoForward" ]; }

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

static uint64_t host_kind(NSURL *url) {
    NSData *host = [url.host.lowercaseString dataUsingEncoding:NSUTF8StringEncoding];
    return agb_host_kind(host.bytes, host.length);
}

static void show_branch(AgbPage *p);

@implementation AgbPage
/// Tells the app how the load `number` ended: with `why` it failed.
- (void)end:(NSNumber *)number why:(NSString *)why {
    if (number.unsignedLongLongValue == self.load) { self.ended = YES; self.refused = NO; self.web.lends = !why && (self.flags & NV_TAB); }
    if (why) emit(self, @"failed", @{ @"load" : number, @"error" : why });
    else emit(self, @"loaded", @{ @"load" : number });
}
/// The last load ends because the page went where it may not.
- (void)barred:(NSString *)why {
    [self end:@(self.load) why:why];
    self.refused = YES;
}
/// Where the page is. One that may go to other sites counts as there once their document shows.
- (NSURL *)at { return (self.flags & NV_BROWSE) ? (self.shown ?: self.home) : self.web.URL; }
- (void)report {
    NSString *title = agb_whole(self.web.title ?: @""), *at = [self at].absoluteString ?: @"";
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
    if (!agb_hidden()) NSBeep();
    emit(self, @"refused", @{ @"why" : why });
    return NO;
}
- (BOOL)takeFiles:(NSPasteboard *)board drop:(BOOL)drop at:(NSPoint)at {
    if (!self.files || self.saving) {
        return [self refuse:@"The page isn't ready to receive files"];
    }
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSURL *url in agb_files_on(board)) if (url.filePathURL.path.length) [paths addObject:url.filePathURL.path];
    if (paths.count) { [self giveFiles:paths drop:drop at:at]; return YES; }
    BOOL large = NO;
    NSData *picture = agb_dragged_picture(board, &large);
    if (!picture.length) {
        return [self refuse:large ? @"The picture is too large" : @"The picture could not be read"];
    }
    agb_keep_picture(picture);
    self.saving = YES;
    emit(self, @"files", @{ @"turn" : @(self.turn), @"drop" : @(drop), @"x" : @(at.x), @"y" : @(at.y) });
    return YES;
}
- (void)webView:(WKWebView *)w didCommitNavigation:(WKNavigation *)n {
    if (agb_calls_taken(self.flags)) emit(self, @"document", nil);
    if (self.flags & NV_ACCEPT) [self endFiles:@"document changed"];
    self.given = n && objc_getAssociatedObject(n, kGiven) != nil;
    self.own = !(n && objc_getAssociatedObject(n, kNote));
    self.fresh = load_of(self, n).unsignedLongLongValue == self.load;
    if ((self.flags & NV_AWAY) && (self.flags & NV_BRIDGE)) emit(self, @"left", nil);
    self.shown = w.URL;
    [self wearLook];
    [self report];
}

/// Gives the strip and the ground the colors that came with the last look.
- (void)wearLook {
    NSColor *ground = self.look.firstObject, *ink = self.look.lastObject, *quiet = [ink colorWithAlphaComponent:0.55];
    if (!ground) return;
    self.look = nil;
    self.box.layer.backgroundColor = ground.CGColor;
    self.web.underPageBackgroundColor = ground;
    self.label.textColor = ink;
    self.source.textColor = self.compared.textColor = self.alone.textColor = quiet;
    if (self.box.window) self.strip.appearance = [NSAppearance appearanceNamed:self.box.window.effectiveAppearance.name];
    if (self.branch) show_branch(self);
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
    if (self.flags & NV_BROWSE) return YES;
    return same_site(url, self.home);
}

/// Whether a page goes on over plain http to a site that is not on this Mac or its network, for where a redirect, a script or
/// a link leads. The transport security of the bundle lets addresses by number through.
- (BOOL)exposed:(NSURL *)url { return [url.scheme.lowercaseString isEqual:@"http"] && !(host_kind(url) & NV_HOST_NEAR); }

/// Whether a page of another Mac leads to this one's loopback, for where a redirect, a script, a link or a frame goes.
- (BOOL)astray:(NSURL *)url {
    if (!(self.flags & NV_AWAY) || url.isFileURL) return NO;
    // The port that ssh forwards for this page: the app loads no other address of the loopback.
    if (self.home && !self.home.isFileURL && same_site(url, self.home)) return NO;
    return (host_kind(url) & NV_HOST_LOOPBACK) != 0;
}

/// Asks whether to open the link in the browser, and returns whether it does. The question takes the keyboard, and a
/// script can press a link too, so only the user's own press in a page on screen gets it, and Return does not open
/// the link. One that leads `astray` is only named.
- (BOOL)offer:(WKNavigationAction *)a astray:(BOOL)astray {
    // What is in the frame of a review was written by nobody we know.
    if ((self.flags & NV_REVIEW) && !a.sourceFrame.isMainFrame) return NO;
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

/// What a review loads: the document of the app, and once in it the frame that is a part of that document.
- (BOOL)admits:(WKNavigationAction *)a {
    if (!a.targetFrame) return NO;
    NSString *to = a.request.URL.absoluteString;
    if (a.targetFrame.isMainFrame) return [to isEqual:@"about:blank"] || [to hasPrefix:@"about:blank#"];
    if (self.framed || ![to isEqual:@"about:srcdoc"]) return NO;
    return self.framed = YES;
}

- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a
    preferences:(WKWebpagePreferences *)p decisionHandler:(void (^)(WKNavigationActionPolicy, WKWebpagePreferences *))done {
    p.allowsContentJavaScript = (self.flags & NV_SCRIPT) != 0;
    BOOL frame = a.targetFrame && !a.targetFrame.isMainFrame;
    // A frame may show what an image could: any web page, but only files inside the grant.
    BOOL ok = (self.flags & NV_REVIEW) ? [self admits:a] : a.targetFrame && ([self allows:a.request.URL] || (frame && !a.request.URL.isFileURL));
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
    self.fresh = NO;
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
        if (number.unsignedLongLongValue != self.load || self.web.isLoading) return;
        self.fresh = self.own;
        if (self.ended) return;
        if (self.own) { [self end:number why:nil]; [self report]; return; }
    }
    [self end:number why:e.localizedDescription ?: @"load failed"];
}
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e in:n]; }
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e in:n]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w {
    if (agb_calls_taken(self.flags)) emit(self, @"document", nil);
    [self endFiles:@"page closed"];
    self.shown = nil;
    self.given = self.own = self.fresh = NO;
    if ((self.flags & NV_AWAY) && (self.flags & NV_BRIDGE)) emit(self, @"left", nil);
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

/// What the page offers for calls, or takes back. The app answers, which has the list.
- (void)offers:(WKScriptMessage *)m reply:(void (^)(id, NSString *))reply {
    NSString *why;
    NSMutableDictionary *offer = [agb_calls_offer(m, &why) mutableCopy];
    if (!offer) return reply(nil, why);
    uint64_t rid = g_next_reply++;
    g_replies[@(rid)] = reply;
    offer[@"reply"] = @(rid);
    emit(self, @"offers", offer);
}

/// An event of `agterm.emit`. The app answers once it is recorded, here or on the Mac that the page is from.
- (void)emits:(WKScriptMessage *)m reply:(void (^)(id, NSString *))reply {
    // A second's more than the page's own script lets through, whose clock is another one.
    CFTimeInterval now = CACurrentMediaTime();
    self.room = self.roomed ? MIN(NV_EVENT_BUNCH + NV_EVENT_RATE, self.room + (now - self.roomed) * NV_EVENT_RATE) : NV_EVENT_BUNCH + NV_EVENT_RATE;
    self.roomed = now;
    if (self.room < 1) {
        // Nothing of it gets to the app. The answer takes its time, so that a page that sends the next one after it is held up too.
        NSString *why = [NSString stringWithFormat:@"emit: the page sends too many events, more than %llu in a second", (uint64_t)NV_EVENT_RATE];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ reply(nil, why); });
        return;
    }
    self.room -= 1;
    // Of a page of another Mac only the document that the app itself loaded, as for its requests.
    if (!self.fresh || ((self.flags & NV_AWAY) && !self.given)) return reply(nil, @"the page closed or loaded another document");
    NSString *why;
    NSMutableDictionary *event = [agb_calls_emit(m, &why) mutableCopy];
    if (!event) return reply(nil, why);
    uint64_t rid = g_next_reply++;
    g_replies[@(rid)] = reply;
    event[@"reply"] = @(rid);
    event[@"load"] = @(self.load);
    emit(self, @"emits", event);
}

- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m
    replyHandler:(void (^)(id, NSString *))reply {
    if ([m.name isEqual:@"agtermCalls"]) {
        // Before anything is counted, or a site in a frame could use up what the page may send.
        if (!m.frameInfo.isMainFrame) return reply(nil, @"requests from frames are refused");
        if (agb_calls_emits(m)) return [self emits:m reply:reply];
        // What a page of another Mac offers nobody can call.
        return agb_calls_taken(self.flags) ? [self offers:m reply:reply] : reply(nil, @"invalid registration");
    }
    if ([m.name isEqual:@"agtermFiles"]) {
        if (!m.frameInfo.isMainFrame) return reply(nil, @"requests from frames are refused");
        [self endFiles:@"document changed"];
        self.files = reply;
        return;
    }
    if (!m.frameInfo.isMainFrame || ![m.body isKindOfClass:NSDictionary.class] || ![NSJSONSerialization isValidJSONObject:m.body]) {
        return reply(nil, @"invalid request");
    }
    if (self.flags & NV_VIEWER) {
        emit(self, @"view", m.body);
        return reply(@YES, nil);
    }
    if (self.flags & NV_AWAY) {
        // It is for that Mac, which puts in what is missing. Nothing of it runs here.
        if (!self.given) return reply(nil, @"this document cannot ask the other Mac");
        NSData *line = [NSJSONSerialization dataWithJSONObject:m.body options:0 error:nil];
        if (line.length > NV_MOST_ASKED) return reply(nil, @"the request is too large");
        uint64_t rid = g_next_reply++;
        g_replies[@(rid)] = reply;
        emit(self, @"asks", @{ @"reply" : @(rid), @"line" : [[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding] });
        return;
    }
    NSString *line = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:m.body options:0 error:nil] encoding:NSUTF8StringEncoding];
    uint64_t rid = g_next_reply++;
    g_replies[@(rid)] = reply;
    emit(self, @"request", @{ @"reply" : @(rid), @"line" : line });
}

- (void)closeTapped { emit(self, @"close", nil); }
- (void)hideTapped { emit(self, @"hide", nil); }
// The app keeps the history of a viewer's page itself.
- (void)backTapped { if (self.flags & NV_VIEWER) emit(self, @"go", @{ @"to" : @"back" }); else [self.web goBack]; }
- (void)forwardTapped { if (self.flags & NV_VIEWER) emit(self, @"go", @{ @"to" : @"forward" }); else [self.web goForward]; }
- (void)treesTapped {
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    for (NSDictionary *tree in self.trees) {
        NSString *title = tree[@"title"], *sub = tree[@"sub"];
        NSMenuItem *item = [menu addItemWithTitle:title action:@selector(treePicked:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = tree[@"path"];
        item.state = [tree[@"on"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
        if (@available(macOS 14.4, *)) item.subtitle = sub;
        else item.title = [NSString stringWithFormat:@"%@ — %@", title, sub];
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, self.branch.isFlipped ? NSHeight(self.branch.bounds) + 4 : -4) inView:self.branch];
}
- (void)treePicked:(NSMenuItem *)item { emit(self, @"worktree", @{ @"path" : item.representedObject }); }
- (void)changesTapped { emit(self, @"diff", nil); }
- (void)reloadTapped { emit(self, @"reload", nil); }
- (void)browserTapped { if (!agb_hidden()) agb_page_do(self.ident, NV_DO_BROWSER); }
- (void)finderTapped { if (!agb_hidden()) agb_page_do(self.ident, NV_DO_FINDER); }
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
    NSButton *b = [AgbStripButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:tip] target:p action:action];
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

/// Where the app's own scripts run in a page, apart from the page's.
static WKContentWorld *own_world(void) { return [WKContentWorld worldWithName:@"agterm"]; }

/// Runs a script in every main frame before the document's own.
static void add_script(WKUserContentController *ucc, NSString *source, WKContentWorld *world) {
    [ucc addUserScript:[[WKUserScript alloc] initWithSource:source injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:world]];
}

/// The look of the documents of a page, first of its scripts. The app's scripts there find the sheet as `agtermStyle`.
static NSString *style_script(NSString *css) {
    NSData *quoted = [NSJSONSerialization dataWithJSONObject:@[ css ] options:0 error:nil];
    return [NSString stringWithFormat:@"{const s=globalThis.agtermStyle=document.createElement('style');s.textContent=%@[0];"
        "(document.head||document.documentElement).prepend(s)}", [[NSString alloc] initWithData:quoted encoding:NSUTF8StringEncoding]];
}

/// `file` is the one the page was opened with, none for a web address or one of another Mac. `script` is there in every
/// document of a page with `NV_VIEWER`, before its own text, in the world where `agb_page_run` and `agb_page_send` call it.
uint64_t agb_page_open(uint64_t win, uint64_t host, uint64_t wake, uint64_t ident, uint64_t flags,
                       const uint8_t *css, size_t css_len,
                       const uint8_t *bg, size_t bg_len, const uint8_t *fg, size_t fg_len,
                       const uint8_t *file, size_t file_len, const uint8_t *script, size_t script_len) {
    NSWindow *window = agb_window(win);
    if (!window) return 0;
    if (!g_pages) {
        g_pages = [NSMutableDictionary new];
        g_replies = [NSMutableDictionary new];
    }
    @autoreleasepool {
        AgbPage *p = [AgbPage new];
        p.ident = ident; p.host = host; p.wake = wake; p.flags = flags;
        p.file = file_len ? [NSURL fileURLWithPath:str(file, file_len) isDirectory:NO] : nil;
        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        cfg.websiteDataStore = (flags & NV_PERSISTENT) ? saved_store() : WKWebsiteDataStore.nonPersistentDataStore;
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = NO;
        // A file that names no encoding is UTF-8, as it is when shown without a folder grant.
        @try { [cfg.preferences setValue:@"UTF-8" forKey:@"defaultTextEncodingName"]; } @catch (NSException *e) { }
        WKUserContentController *ucc = cfg.userContentController;
        WKContentWorld *own = own_world(), *theirs = WKContentWorld.pageWorld;
        add_script(ucc, style_script(str(css, css_len)), own);
        agb_insert_track(ucc);
        if (flags & NV_VIEWER) {
            [ucc addScriptMessageHandlerWithReply:p contentWorld:own name:@"agterm"];
            add_script(ucc, str(script, script_len), own);
        }
        if (flags & NV_BRIDGE) {
            [ucc addScriptMessageHandlerWithReply:p contentWorld:own name:@"agterm"];
            add_script(ucc, kTagScript, own);
            if (flags & NV_SCRIPT) {
                [ucc addScriptMessageHandlerWithReply:p contentWorld:theirs name:@"agterm"];
                if (agb_calls_heard(flags)) [ucc addScriptMessageHandlerWithReply:p contentWorld:theirs name:@"agtermCalls"];
                add_script(ucc, [NSString stringWithFormat:kRequestScript, agb_calls_script(flags)], theirs);
            }
        }
        if ((flags & NV_ACCEPT) && (flags & NV_SCRIPT)) {
            [ucc addScriptMessageHandlerWithReply:p contentWorld:theirs name:@"agtermFiles"];
            add_script(ucc, kFilesScript, theirs);
        }
        NSColor *ground = agb_color(str(bg, bg_len), NSColor.windowBackgroundColor), *ink = agb_color(str(fg, fg_len), NSColor.labelColor);
        p.box = [[AgbBox alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)];
        p.box.wantsLayer = YES;
        p.box.layer.backgroundColor = ground.CGColor;
        p.box.layer.masksToBounds = YES;
        p.box.hidden = YES;
        p.web = [[AgbWebView alloc] initWithFrame:p.box.bounds configuration:cfg];
        p.box.shell = p.web.shell = agb_shell_view(window);
        p.web.host = host;
        __weak AgbPage *page = p;
        p.web.onFocus = ^{ if (page) emit(page, @"focus", nil); };
        p.web.quiet = (flags & NV_PANEL) != 0;
        p.web.leavesDrops = (flags & NV_DROPS) != 0;
        if (flags & NV_TAB) watch_loans();
        p.web.submits = (flags & NV_REVIEW) != 0;
        if (flags & NV_FILES) p.web.onTab = ^{ if (page) emit(page, @"tree", nil); };
        if ((flags & NV_ACCEPT) && (flags & NV_SCRIPT)) p.web.onFiles = ^BOOL(NSPasteboard *board, BOOL drop, NSPoint at) { return [page takeFiles:board drop:drop at:at]; };
        p.web.cancels = (flags & (NV_ESC | NV_VIEWER)) != 0;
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
        [p.web addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
            options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:p.box userInfo:nil]];
        if (!(flags & NV_CHROMELESS)) {
            // The title gives way first.
            p.label = strip_label(ink, NSLineBreakByTruncatingTail, 1);
            p.source = strip_label([ink colorWithAlphaComponent:0.55], NSLineBreakByTruncatingMiddle, 2);
            NSView *rest = [NSView new];
            [rest setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
            NSMutableArray *views = [NSMutableArray new];
            if (flags & NV_NAVIGATION) {
                p.back = strip_button(p, @"chevron.left", @"Back", @selector(backTapped));
                p.forward = strip_button(p, @"chevron.right", @"Forward", @selector(forwardTapped));
                p.back.enabled = p.forward.enabled = NO;
                [views addObjectsFromArray:@[ p.back, p.forward ]];
            }
            if (flags & (NV_NAVIGATION | NV_ROW)) [views addObject:strip_button(p, @"arrow.clockwise", @"Reload", @selector(reloadTapped))];
            [views addObjectsFromArray:@[ p.label, p.source, rest ]];
            if (flags & NV_FILES) {
                p.compared = strip_label([ink colorWithAlphaComponent:0.55], NSLineBreakByTruncatingMiddle, 3);
                p.changes = [AgbStripButton buttonWithTitle:@"Diff" target:p action:@selector(changesTapped)];
                p.changes.bordered = NO;
                p.changes.font = [NSFont systemFontOfSize:12];
                p.changes.imagePosition = NSImageLeading;
                p.changes.refusesFirstResponder = YES;
                p.compared.hidden = p.changes.hidden = YES;
                p.branch = [AgbStripButton buttonWithTitle:@"" target:p action:@selector(treesTapped)];
                p.branch.bordered = NO;
                p.branch.refusesFirstResponder = YES;
                p.branch.lineBreakMode = NSLineBreakByTruncatingMiddle;
                [p.branch setContentCompressionResistancePriority:4 forOrientation:NSLayoutConstraintOrientationHorizontal];
                p.alone = strip_label(p.compared.textColor, NSLineBreakByTruncatingMiddle, 4);
                // A long name leaves room for the title and for what is compared.
                for (NSView *v in @[ p.branch, p.alone ]) [v.widthAnchor constraintLessThanOrEqualToConstant:240].active = YES;
                p.branch.hidden = p.alone.hidden = YES;
                [views addObjectsFromArray:@[ p.compared, p.branch, p.alone, p.changes ]];
            }
            // Only a file's or a site's own page can do without the app, not one made here of markdown.
            if ((flags & NV_NAVIGATION) && !(flags & (NV_VIEWER | NV_FAR))) {
                [views addObject:strip_button(p, @"safari", @"Open in Browser", @selector(browserTapped))];
                [views addObject:(flags & NV_BRIDGE) ? strip_button(p, @"arrow.up.forward.app", @"Show in Finder", @selector(finderTapped))
                                                     : strip_button(p, @"link", @"Copy Link", @selector(linkTapped))];
            }
            if (!(flags & NV_ROW)) [views addObject:strip_button(p, @"eye.slash", @"Hide", @selector(hideTapped))];
            if (!(flags & NV_REVIEW)) [views addObject:strip_button(p, @"xmark", @"Close", @selector(closeTapped))];
            NSStackView *row = [NSStackView stackViewWithViews:views];
            row.translatesAutoresizingMaskIntoConstraints = YES;
            row.edgeInsets = NSEdgeInsetsMake(0, 10, 0, 8);
            row.appearance = [NSAppearance appearanceNamed:window.effectiveAppearance.name];
            p.strip = row;
            [p.box addSubview:row];
        }
        for (NSString *k in watched()) [p.web addObserver:p forKeyPath:k options:0 context:NULL];
        [window.contentView addSubview:p.box positioned:NSWindowAbove relativeTo:nil];
        g_pages[@(ident)] = p;
    }
    return 1;
}

/// Another look for the next loads of a page, as it was opened with one. The strip changes with the document, and with `now` at once.
void agb_page_dress(uint64_t ident, uint64_t now, const uint8_t *css, size_t css_len, const uint8_t *bg, size_t bg_len,
                    const uint8_t *fg, size_t fg_len) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    if (!p) return;
    WKUserContentController *ucc = p.web.configuration.userContentController;
    // WebKit's list is emptied with the scripts, and a `copy` of it is the same list.
    NSArray<WKUserScript *> *scripts = [NSArray arrayWithArray:ucc.userScripts];
    [ucc removeAllUserScripts];
    add_script(ucc, style_script(str(css, css_len)), own_world());
    for (NSUInteger i = 1; i < scripts.count; i++) [ucc addUserScript:scripts[i]];
    p.look = @[ agb_color(str(bg, bg_len), NSColor.windowBackgroundColor), agb_color(str(fg, fg_len), NSColor.labelColor) ];
    if (now) [p wearLook];
}

/// The page's strip: its title, where it comes from, dimmed, and that in full for the tooltip.
void agb_page_label(uint64_t ident, const uint8_t *title, size_t title_len, const uint8_t *source, size_t source_len,
                    const uint8_t *tip, size_t tip_len) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    p.label.stringValue = str(title, title_len);
    // Alone it can be a site, whose end says whose it is.
    p.label.lineBreakMode = source_len ? NSLineBreakByTruncatingTail : NSLineBreakByTruncatingMiddle;
    p.source.stringValue = source_len ? [@"·  " stringByAppendingString:str(source, source_len)] : @"";
    p.source.hidden = source_len == 0;
    p.label.toolTip = p.source.toolTip = str(tip, tip_len);
}

/// Whether Back and Forward of the strip have somewhere to go. AppKit dims a button that is not enabled.
void agb_page_steps(uint64_t ident, uint64_t back, uint64_t forward) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    p.back.enabled = back != 0;
    p.forward.enabled = forward != 0;
    for (NSView *b in p.strip.subviews) [p.box.window invalidateCursorRectsForView:b];
}

/// The switch between a file and its changes in the strip of a Files page, `state` one of `NV_SWITCH_*`, and the text beside it.
void agb_page_switch(uint64_t ident, uint64_t state, const uint8_t *help, size_t help_len, const uint8_t *text, size_t text_len,
                     const uint8_t *tip, size_t tip_len) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    BOOL on = state == NV_SWITCH_ON;
    p.changes.hidden = state == NV_SWITCH_NONE;
    p.changes.image = [NSImage imageWithSystemSymbolName:on ? @"plusminus.circle.fill" : @"plusminus.circle" accessibilityDescription:nil];
    p.changes.contentTintColor = on ? NSColor.controlAccentColor : nil;
    p.changes.toolTip = str(help, help_len);
    p.changes.accessibilityValue = on ? @"on" : @"off";
    p.compared.stringValue = str(text, text_len);
    p.compared.hidden = text_len == 0;
    p.compared.toolTip = str(tip, tip_len);
}

/// A symbol as a part of a text.
static NSAttributedString *symbol_text(NSString *symbol, CGFloat size, NSFontWeight weight, NSColor *ink) {
    NSImageSymbolConfiguration *look = [[NSImageSymbolConfiguration configurationWithPointSize:size weight:weight]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ ink ]]];
    NSTextAttachment *part = [NSTextAttachment new];
    part.image = [[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] imageWithSymbolConfiguration:look];
    return [NSAttributedString attributedStringWithAttachment:part];
}

/// Puts the branch into the strip as it fits: a narrow one has no name, only the way to the other worktrees.
static void show_branch(AgbPage *p) {
    BOOL narrow = NSWidth(p.strip.frame) - 20 <= 480, some = p.trees.count > 0;
    p.branch.hidden = !some;
    p.alone.hidden = some || narrow || !p.branchName.length;
    NSColor *ink = p.compared.textColor;
    NSMutableParagraphStyle *line = [NSMutableParagraphStyle new];
    line.lineBreakMode = NSLineBreakByTruncatingMiddle;
    NSDictionary *plain = @{ NSFontAttributeName : [NSFont systemFontOfSize:12], NSForegroundColorAttributeName : ink ?: NSColor.labelColor };
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithAttributedString:symbol_text(@"arrow.triangle.branch", 11, NSFontWeightRegular, ink ?: NSColor.labelColor)];
    if (!some || !narrow) [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:p.branchName ?: @""] attributes:plain]];
    if (some) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:plain]];
        [text appendAttributedString:symbol_text(@"chevron.down", 8, NSFontWeightSemibold, ink ?: NSColor.labelColor)];
    }
    [text addAttribute:NSParagraphStyleAttributeName value:line range:NSMakeRange(0, text.length)];
    if (some) p.branch.attributedTitle = text; else p.alone.attributedStringValue = text;
}

/// The branch in the strip of a Files page, "" for none, with its tooltip, and the worktrees to choose from, see `native.blood`.
void agb_page_branch(uint64_t ident, const uint8_t *name, size_t name_len, const uint8_t *tip, size_t tip_len, const uint8_t *trees, size_t trees_len) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    if (!p.branch) return;
    p.branchName = str(name, name_len);
    NSArray *list = trees_len ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:trees length:trees_len] options:0 error:nil] : nil;
    p.trees = [list isKindOfClass:NSArray.class] ? list : nil;
    p.branch.toolTip = p.alone.toolTip = str(tip, tip_len);
    p.branch.accessibilityLabel = p.alone.accessibilityLabel = str(tip, tip_len);
    show_branch(p);
}

void agb_page_zoom(uint64_t ident, float zoom) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    p.web.pageZoom = zoom;
}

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
    if (!(p.flags & NV_AWAY)) { give_load(load(p.web), p.load); return; }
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

/// `kind` is one of `NV_LOAD_*`. `number` comes back with `loaded` and `failed`.
uint64_t agb_page_load(uint64_t ident, uint64_t number, uint64_t kind, const uint8_t *source, size_t source_len, const uint8_t *grant, size_t grant_len) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    if (!p) return 0;
    p.load = number;
    p.ended = p.framed = p.fresh = NO;
    __weak AgbPage *page = p;
    p.web.onSwitch = (p.flags & NV_FILES) && kind == NV_LOAD_READ ? ^{ if (page) emit(page, @"diff", nil); } : nil;
    NSString *text = str(source, source_len);
    if (kind == NV_LOAD_TEXT) {
        load_fenced(p, ^(WKWebView *web) { return [web loadHTMLString:text baseURL:nil]; });
    } else if (kind == NV_LOAD_NOTE) {
        load_fenced(p, ^(WKWebView *web) {
            WKNavigation *n = [web loadHTMLString:text baseURL:nil];
            if (n) objc_setAssociatedObject(n, kNote, @YES, OBJC_ASSOCIATION_RETAIN);
            return n;
        });
    } else if (kind == NV_LOAD_SEALED) {
        load_sealed(p, ^(WKWebView *web) { return [web loadHTMLString:text baseURL:nil]; });
    } else if (kind == NV_LOAD_READ) {
        NSData *d = agb_take_answer();
        NSString *kind = agb_picture_kind(d);
        if (agb_is_pdf(d)) {
            load_sealed(p, ^(WKWebView *web) { return [web loadData:d MIMEType:@"application/pdf" characterEncodingName:@"utf-8" baseURL:[NSURL URLWithString:@"about:blank"]]; });
        } else if (kind) {
            // WebKit shows nothing of a picture loaded as a page of its own from memory.
            NSString *html = [NSString stringWithFormat:@"<!doctype html><style>:root{color-scheme:light dark}body{margin:0;height:100vh;overflow:hidden}"
                                                        @"img{display:block;width:100%%;height:100%%;object-fit:contain}</style><img src=\"data:image/%@;base64,%@\">",
                                                        kind, [d base64EncodedStringWithOptions:0]];
            load_sealed(p, ^(WKWebView *web) { return [web loadHTMLString:html baseURL:nil]; });
        } else return 0;
    } else if (kind == NV_LOAD_FILE) {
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

/// Before a page goes from under the pointer, or something comes over it: the arrow, as in `mouseExited:` of its box.
static void leave_pointer(AgbPage *p) {
    NSWindow *w = p.box.window;
    if (!w.isKeyWindow || agb_page_over(w, w.mouseLocationOutsideOfEventStream) != p.web) return;
    set_arrow(p.web.shell);
}

/// The pointer moves over a page wherever it lies, and would change its look there. The WebKit of macOS 26 (624) hears of it in a
/// hidden page too, by agterm's account.
static void ignore_moves(AgbPage *p, BOOL on) {
    if ([p.web respondsToSelector:@selector(_setIgnoresMouseMoveEvents:)]) [p.web _setIgnoresMouseMoveEvents:on];
}

/// Points from the top left of the window's content. `strip` is the height of the page's strip, 0 without one, and `left` the width
/// beside the web view that the app draws in, below the strip.
void agb_page_place(uint64_t ident, float x, float y, float w, float h, float radius, float strip, float left, uint64_t shown, uint64_t focus) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    NSView *root = p.box.superview;
    if (!root) return;
    CGFloat top = root.isFlipped ? y : root.bounds.size.height - y - h;
    p.box.frame = NSMakeRect(x, top, w, h);
    p.box.layer.cornerRadius = radius;
    p.web.frame = NSMakeRect(left, 0, MAX(0, w - left), MAX(0, h - strip));
    BOOL other = NSWidth(p.strip.frame) != w;
    p.strip.frame = NSMakeRect(0, h - strip, w, strip);
    if (other && p.branch) show_branch(p);
    BOOL had = agb_holds_keys(p.box);
    if ((!shown || focus == NV_KEYS_TAKE) && had) [root.window makeFirstResponder:p.web.shell];
    if (!shown) leave_pointer(p);
    p.box.hidden = !shown;
    ignore_moves(p, !shown);
    p.web.placing = YES;
    if (shown && focus == NV_KEYS_GIVE && !had) [root.window makeFirstResponder:p.web];
    p.web.placing = NO;
}

/// After `agb_page_place`: `under` 1 when the page lies behind a floating overlay, which dims it by `dim`; `holes` as in
/// `AgbBox`, from the top left of the page.
void agb_page_under(uint64_t ident, uint64_t under, float dim, const float *holes, size_t count) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    if (!p) return;
    p.box.holes = [NSData dataWithBytes:holes length:count * sizeof(float)];
    [p.box cut];
    // They are asked again before the next event, when the lid is as it is to be.
    for (NSView *v in p.strip.subviews) [p.box.window invalidateCursorRectsForView:v];
    if (!under && !p.box.lid) return;
    ignore_moves(p, under != 0 || p.box.hidden);
    if (!under) {
        [p.box.lid removeFromSuperview];
        p.box.lid = nil;
        return;
    }
    if (!p.box.lid) {
        leave_pointer(p);
        AgbLid *lid = [[AgbLid alloc] initWithFrame:p.box.bounds];
        lid.shell = (NSView<NSDraggingDestination> *)p.web.shell;
        lid.wantsLayer = YES;
        [lid registerForDraggedTypes:agb_dragged_types()];
        [p.box addSubview:lid];
        p.box.lid = lid;
    }
    p.box.lid.frame = p.box.bounds;
    p.box.lid.layer.backgroundColor = [[NSColor colorWithCGColor:p.box.layer.backgroundColor] colorWithAlphaComponent:dim].CGColor;
}

static AgbWebView *keyed_page(uint64_t win) {
    NSResponder *first = agb_window(win).firstResponder;
    return [first isKindOfClass:AgbWebView.class] ? (AgbWebView *)first : nil;
}

void agb_page_held(uint64_t win, uint64_t held) {
    AGB_POOL;
    AgbWebView *web = keyed_page(win);
    if (web.lends) [web heldNow:held];
}

uint64_t agb_page_key_test(uint64_t win, uint64_t code, uint64_t held, uint64_t up) {
    AGB_POOL;
    AgbWebView *web = keyed_page(win);
    if (!agb_hidden() || !web) return 0;
    NSEventModifierFlags flags = (held & AGB_COMMAND ? NSEventModifierFlagCommand : 0) | (held & AGB_SHIFT ? NSEventModifierFlagShift : 0) |
        (held & AGB_OPTION ? NSEventModifierFlagOption : 0) | (held & AGB_CONTROL ? NSEventModifierFlagControl : 0);
    NSString *typed = code == kVK_Tab ? (held & AGB_SHIFT ? @"\x19" : @"\t") : code == kVK_Return ? @"\r" : code == kVK_Escape ? @"\x1b" : @"a";
    NSEvent *event = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:web.window.windowNumber context:nil characters:typed
        charactersIgnoringModifiers:typed isARepeat:(held & AGB_REPEAT) != 0 keyCode:(unsigned short)code];
    // Through the window, as the keyboard's own events go: with Control as a key equivalent first.
    if (!up && (held & (AGB_CONTROL | AGB_COMMAND)) && [web.window performKeyEquivalent:event]) return 1;
    [web.window sendEvent:event];
    return 1;
}

/// Loads what the page shows now once more, as the load `number`. 0 when there is none, until a first load has got through.
uint64_t agb_page_reload(uint64_t ident, uint64_t number) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    if (!p.web.backForwardList.currentItem) return 0;
    p.load = number;
    p.ended = p.framed = p.fresh = NO;
    if (p.given) give_load([p.web reload], number); else number_load([p.web reload], number);
    return 1;
}

/// `op` is one of `NV_DO_*`.
uint64_t agb_page_do(uint64_t ident, uint64_t op) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    if (!p) return 0;
    switch (op) {
        case NV_DO_BACK: return [p.web goBack] != nil;
        case NV_DO_FORWARD: return [p.web goForward] != nil;
        case NV_DO_BROWSER: {
            // The browser itself, not what opens the file's type.
            NSURL *u = [p outside], *app = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:@"https://example.com"]];
            if (!u || !app) return 0;
            [NSWorkspace.sharedWorkspace openURLs:@[ u ] withApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:nil];
            return 1;
        }
        case NV_DO_FINDER: {
            NSURL *u = p.web.URL.isFileURL ? p.web.URL : p.file;
            if (!u.isFileURL) return 0;
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ u ]];
            return 1;
        }
        case NV_DO_KEYS: return [p.web.window makeFirstResponder:p.web];
    }
    return 0;
}

void agb_page_close(uint64_t ident) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    if (!p) return;
    leave_pointer(p);
    [p endFiles:@"page closed"];
    p.web.onFiles = nil;
    NSWindow *w = p.box.window;
    BOOL had = agb_holds_keys(p.box);
    for (NSString *k in watched()) [p.web removeObserver:p forKeyPath:k];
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
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    if (!p || p.turn != turn || !p.saving) return;
    p.saving = NO;
    if (path_len) [p giveFiles:@[ str(path, path_len) ] drop:drop != 0 at:NSMakePoint(x, y)];
}

void agb_reply(uint64_t rid, const uint8_t *line, size_t line_len) {
    AGB_POOL;
    void (^reply)(id, NSString *) = g_replies[@(rid)];
    if (!reply) return;
    [g_replies removeObjectForKey:@(rid)];
    NSDictionary *r = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:line_len] options:0 error:nil];
    // It can be another Mac's, which may write anything.
    if (![r isKindOfClass:NSDictionary.class] || ![r[@"ok"] isKindOfClass:NSNumber.class]) return reply(nil, @"invalid reply");
    if (![r[@"ok"] boolValue]) return reply(nil, [r[@"error"] isKindOfClass:NSString.class] ? r[@"error"] : @"refused");
    reply(r[@"result"] ?: @{}, nil);
}

// One of `NV_CLEAR_*`; done is not told yet.
static uint64_t g_clear = NV_CLEAR_IDLE;

/// Starts removing the saved store, which can take WebKit seconds. Returns how many pages keep the store in
/// use; it starts only at 0.
uint64_t agb_browser_clear(void) {
    AGB_POOL;
    uint64_t open = 0;
    for (AgbPage *p in g_pages.objectEnumerator) open += (p.flags & NV_PERSISTENT) != 0;
    if (open) return open;
    g_clear = NV_CLEAR_BUSY;
    [saved_store() removeDataOfTypes:WKWebsiteDataStore.allWebsiteDataTypes modifiedSince:NSDate.distantPast
        completionHandler:^{ g_clear = NV_CLEAR_DONE; }];
    return 0;
}

/// Where the removal is. Reading the end of it makes it idle again.
uint64_t agb_browser_clearing(void) {
    uint64_t now = g_clear;
    if (now == NV_CLEAR_DONE) g_clear = NV_CLEAR_IDLE;
    return now;
}

// For the other native files.
WKWebView *agb_page_web(uint64_t ident) { return ((AgbPage *)g_pages[@(ident)]).web; }

BOOL agb_page_tell(uint64_t ident, NSString *kind, NSDictionary *more) {
    AgbPage *p = g_pages[@(ident)];
    if (p) emit(p, kind, more);
    return p != nil;
}

/// The page that lies in front at a point of a window, nil when the app's own view does. One behind a floating overlay leaves it to
/// that view.
WKWebView *agb_page_over(NSWindow *w, NSPoint at) {
    WKWebView *over = nil;
    for (AgbPage *p in g_pages.objectEnumerator) {
        if (p.box.window == w && !p.box.hidden && !p.box.lid && NSPointInRect([p.web convertPoint:at fromView:nil], p.web.bounds)) over = p.web;
    }
    return over;
}

id agb_page_ask(WKWebView *web, NSString *js, NSDictionary *args, WKContentWorld *world, BOOL *late) {
    __block BOOL done = NO;
    __block id got = nil;
    [web callAsyncJavaScript:js arguments:args inFrame:nil inContentWorld:world completionHandler:^(id r, NSError *e) { got = r; done = YES; }];
    BOOL told = agb_spin(&done, 5);
    if (late) *late = !told;
    return told ? got : nil;
}

/// Reads the main frame as it is now, `{page,title,html|text}` or `{error}`, and returns its size.
static uint64_t run_script(AgbPage *p, NSString *js) {
    if (!p) return agb_answer(nil);
    BOOL late;
    id got = agb_page_ask(p.web, js, @{}, own_world(), &late);
    if (late) got = @{ @"error" : @"the page did not answer after 5 seconds" };
    if (![got isKindOfClass:NSDictionary.class]) got = @{ @"error" : @"the page could not be read" };
    return agb_answer([NSJSONSerialization dataWithJSONObject:got options:0 error:nil]);
}

uint64_t agb_page_read(uint64_t ident, uint64_t visible) {
    AGB_POOL;
    return run_script(g_pages[@(ident)], [NSString stringWithFormat:@"return {page:location.href,title:document.title,%@}",
        visible ? @"text:document.body?document.body.innerText:''" : @"html:document.documentElement.outerHTML"]);
}

uint64_t agb_page_run(uint64_t ident, const uint8_t *js, size_t js_len) {
    AGB_POOL;
    return run_script(g_pages[@(ident)], str(js, js_len));
}

void agb_page_send(uint64_t ident, const uint8_t *js, size_t js_len) {
    AGB_POOL;
    AgbPage *p = g_pages[@(ident)];
    [p.web callAsyncJavaScript:str(js, js_len) arguments:@{} inFrame:nil inContentWorld:own_world() completionHandler:nil];
}

uint64_t agb_page_snapshot(uint64_t ident, const uint8_t *path, size_t path_len) {
    AGB_POOL;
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
    return agb_spin(&done, 5) && ok;
}

/// Whether the user typed or clicked in a page of the window since the last call.
uint64_t agb_page_used(uint64_t win) {
    AGB_POOL;
    NSWindow *w = agb_window(win);
    if (!w || g_used != w) return 0;
    g_used = nil;
    return 1;
}
