// What is dropped on a window, what a drag or the clipboard holds, and the clipboard of a test run.
#import "agb.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

BOOL agb_has_promises(NSPasteboard *board) {
    for (NSString *type in NSFilePromiseReceiver.readableDraggedTypes) if ([board.types containsObject:type]) return YES;
    return NO;
}

/// The picture of the last drop. An event tells of it, so other answers can come before it is asked for.
static NSData *g_dropped;
void agb_keep_picture(NSData *picture) { g_dropped = picture; }

NSArray<NSURL *> *agb_files_on(NSPasteboard *board) {
    return [board readObjectsForClasses:@[ NSURL.class ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }] ?: @[];
}

BOOL agb_has_files(NSPasteboard *board) {
    return [board canReadObjectForClasses:@[ NSURL.class ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }];
}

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

uint64_t agb_drops_host(NSView *view) { return view ? ((AgbDrops *)objc_getAssociatedObject(view, &kDrops)).host : 0; }

/// No bar of the app is higher.
static const CGFloat kDoubleBand = 80;

/// Files, links, text, a picture: what a drag has to offer for one of these to be of use here.
NSArray<NSPasteboardType> *agb_dragged_types(void) {
    return @[ NSPasteboardTypeFileURL, NSPasteboardTypeURL, NSPasteboardTypeString, NSPasteboardTypePNG, NSPasteboardTypeTIFF ];
}

/// The picture on the pasteboard as PNG, within the limits that the library has for the clipboard.
NSData *agb_dragged_picture(NSPasteboard *board, BOOL *large) {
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
    g_dropped = agb_dragged_picture(board, &large);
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
    agb_post(d.host, d.wake, @{ @"kind" : @"hang", @"win" : @(d.win), @"there" : @(there), @"x" : @(at.x), @"y" : @(at.y) });
}

/// The point of the drag from the view's top left, and what is taken there, one of `NV_DROP_*`.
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
        BOOL some = [drag.draggingPasteboard availableTypeFromArray:agb_dragged_types()] != nil;
        AgbDrops *d = objc_getAssociatedObject(view, &kDrops);
        int takes = drop_at(view, drag, &at);
        BOOL hangs = takes == NV_DROP_FOLDERS && d.folders;
        drag_hangs(d, hangs, at);
        return hangs || (takes == NV_DROP_ANY && some) ? NSDragOperationCopy : NSDragOperationNone;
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
        NSDictionary *what = takes == NV_DROP_ANY || (takes == NV_DROP_FOLDERS && d.folders) ? dragged(drag.draggingPasteboard) : nil;
        if (!what) {
            drag_hangs(d, NO, at);
            return NO;
        }
        // The drop itself ends it.
        d.hangs = NO;
        NSMutableDictionary *event = [@{ @"kind" : @"drop", @"win" : @(d.win), @"x" : @(at.x), @"y" : @(at.y) } mutableCopy];
        [event addEntriesFromDictionary:what];
        agb_post(d.host, d.wake, event);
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
        NSView *view = w && agb_is_window(w) ? agb_shell_view(w) : nil;
        AgbDrops *d = view ? objc_getAssociatedObject(view, &kDrops) : nil;
        if (!d || w.attachedSheet) return e;
        NSPoint p = [view convertPoint:e.locationInWindow fromView:nil];
        if (!view.isFlipped) p.y = view.bounds.size.height - p.y;
        // The window's own three buttons lie over the bar.
        NSView *hit = [w.contentView.superview hitTest:e.locationInWindow];
        if (p.y < 0 || p.y > kDoubleBand || [hit isKindOfClass:NSControl.class]) return e;
        agb_post(d.host, d.wake, @{ @"kind" : @"double", @"win" : @(d.win), @"x" : @(p.x), @"y" : @(p.y) });
        return e;
    }];
}

void agb_drops(uint64_t win, uint64_t host, uint64_t wake, const float *areas, size_t count) {
    NSWindow *w = agb_window(win);
    if (!w) return;
    NSView *view = agb_shell_view(w);
    AgbDrops *d = objc_getAssociatedObject(view, &kDrops);
    if (!d) {
        static Class taught;
        if (!taught) watch_double_clicks();
        if (taught != view.class) teach_drops(taught = view.class);
        d = [AgbDrops new];
        objc_setAssociatedObject(view, &kDrops, d, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [view registerForDraggedTypes:agb_dragged_types()];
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
    NSWindow *w = agb_window(win);
    if (!w) return 0;
    NSView<NSDraggingDestination> *view = (id)agb_shell_view(w);
    AgbTestDrag *drag = [AgbTestDrag new];
    drag.window = w;
    drag.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
    put_things(drag.draggingPasteboard, str(things, things_len));
    drag.draggingLocation = [view convertPoint:NSMakePoint(x, view.isFlipped ? y : view.bounds.size.height - y) toView:nil];
    // A page in front gets it, as from AppKit.
    view = (id)agb_page_over(w, drag.draggingLocation) ?: view;
    id<NSDraggingInfo> info = (id)drag;
    BOOL took = [view draggingEntered:info] == NSDragOperationCopy;
    if (!hold) took = took && [view performDragOperation:info];
    if (!took) [view draggingExited:info];
    // The process of a page reads it later.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [drag.draggingPasteboard releaseGlobally]; });
    return took;
}
