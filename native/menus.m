// The menu bar, the Dock's menu, what Finder and other apps give the app to open, and dialogs.
#import "agb.h"
#import <AppKit/AppKit.h>
#include <sys/stat.h>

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
    agb_post(g_menu_host, g_menu_wake, @{ @"kind" : @"menu", @"menu" : self.menu, @"act" : self.act ?: @"" });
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
    AGB_POOL;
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
    AGB_POOL;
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
    AGB_POOL;
    NSMutableArray *all = [NSMutableArray new];
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) if (top.submenu) [all addObject:@{ @"menu" : top.submenu.title, @"rows" : menu_said(top.submenu) }];
    if (g_dock) [all addObject:@{ @"menu" : @"Dock", @"rows" : menu_said(g_dock) }];
    return agb_answer([NSJSONSerialization dataWithJSONObject:all options:0 error:nil]);
}

uint64_t agb_menu_takes(const uint8_t *key, size_t key_len, uint64_t mods) {
    AGB_POOL;
    NSString *k = str(key, key_len);
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:menu_mods(mods) timestamp:0 windowNumber:0 context:nil
                                    characters:k charactersIgnoringModifiers:k isARepeat:NO keyCode:0xFFFF];
    return [NSApp.mainMenu performKeyEquivalent:event];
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
    if (paths.count) agb_post(g_menu_host, g_menu_wake, @{ @"kind" : @"open", @"paths" : paths });
    // Of several only the last could stay on screen.
    NSString *link = nil;
    for (NSURL *url in urls) if ([url.scheme.lowercaseString isEqual:@"agterm"]) link = url.absoluteString;
    if (link) agb_post(g_menu_host, g_menu_wake, @{ @"kind" : @"link", @"link" : link });
}
@end

void agb_open_test(const uint8_t *paths, size_t paths_len) {
    AGB_POOL;
    NSMutableArray<NSURL *> *urls = [NSMutableArray new];
    for (NSString *path in [str(paths, paths_len) componentsSeparatedByString:@"\n"]) {
        NSURL *url = [path hasPrefix:@"/"] ? [NSURL fileURLWithPath:path] : [NSURL URLWithString:path];
        if (path.length && url) [urls addObject:url];
    }
    [(id<NSApplicationDelegate>)NSApp.delegate application:NSApp openURLs:urls];
}

void agb_folder(uint64_t win, const uint8_t *from, size_t from_len, const uint8_t *place, size_t place_len, const uint8_t *message, size_t message_len) {
    AGB_POOL;
    NSWindow *w = agb_window(win);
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
        if (pressed == NSModalResponseOK && path) agb_post(g_menu_host, g_menu_wake, @{ @"kind" : @"folder", @"win" : @(win), @"place" : to, @"path" : path });
    }];
}

/// Asks where the copy `job` of a file of another Mac goes. The answer comes back as an event, with no path for Cancel and with
/// whether something was there: then the dialog has asked about replacing it. Returns 1 for a sheet on the window, 0 for a
/// dialog of its own, for a window that is gone or not on screen.
uint64_t agb_save_ask(uint64_t win, uint64_t job, const uint8_t *name, size_t name_len, const uint8_t *message, size_t message_len) {
    AGB_POOL;
    NSSavePanel *panel = NSSavePanel.savePanel;
    panel.message = str(message, message_len);
    panel.nameFieldStringValue = str(name, name_len);
    panel.directoryURL = [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    panel.canCreateDirectories = YES;
    panel.extensionHidden = NO;
    void (^done)(NSModalResponse) = ^(NSModalResponse pressed) {
        NSString *to = pressed == NSModalResponseOK ? panel.URL.path : nil;
        struct stat st;
        BOOL there = to && lstat(to.fileSystemRepresentation, &st) == 0;
        agb_post(g_menu_host, g_menu_wake, @{ @"kind" : @"save", @"job" : @(job), @"path" : to ?: @"", @"replaces" : @(there) });
    };
    NSWindow *w = agb_window(win);
    if (w.isVisible) {
        [panel beginSheetModalForWindow:w completionHandler:done];
        return 1;
    }
    [panel beginWithCompletionHandler:done];
    return 0;
}

/// `agb_file_save` on a thread of its own: the disk may be a slow one. What came of it comes back as an event.
void agb_save_start(uint64_t job, const uint8_t *from, size_t from_len, const uint8_t *to, size_t to_len, uint64_t replaces) {
    AGB_POOL;
    NSData *file = [NSData dataWithBytes:from length:from_len], *place = [NSData dataWithBytes:to length:to_len];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        uint64_t said = agb_file_save(file.bytes, file.length, place.bytes, place.length, replaces);
        dispatch_async(dispatch_get_main_queue(), ^{
            agb_post(g_menu_host, g_menu_wake, @{ @"kind" : @"saved", @"job" : @(job), @"said" : @(said) });
        });
    });
}

uint64_t agb_sheet(uint64_t win) {
    AGB_POOL;
    return agb_window(win).attachedSheet != nil;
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
    AGB_POOL;
    NSWindow *w = agb_window(win);
    if (!w) return;
    NSAlert *alert = alert_with(warning, str(title, title_len), str(text, text_len), [str(more, more_len) componentsSeparatedByString:@"\n"]);
    [alert beginSheetModalForWindow:w completionHandler:^(NSModalResponse pressed) {
        if (pressed > NSAlertFirstButtonReturn) agb_post(g_menu_host, g_menu_wake, @{ @"kind" : @"alert", @"button" : @(pressed - NSAlertFirstButtonReturn) });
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
    AGB_POOL;
    NSWindow *w = agb_window(win);
    if (!w) return 0;
    NSMutableArray<NSButton *> *boxes = [NSMutableArray new];
    NSAlert *alert = welcome_with(str(title, title_len), str(text, text_len), [str(options, options_len) componentsSeparatedByString:@"\n"], boxes);
    [alert beginSheetModalForWindow:w completionHandler:^(NSModalResponse pressed) {
        uint64_t picked = 0;
        if (pressed == NSAlertFirstButtonReturn) for (NSUInteger i = 0; i < boxes.count; i++) if (boxes[i].state == NSControlStateValueOn) picked |= 1ull << i;
        agb_post(g_menu_host, g_menu_wake, @{ @"kind" : @"welcome", @"picked" : @(picked) });
    }];
    return 1;
}

/// The menu bar takes its keys before the app sees them. Full screen is the app's own action, whose key can be another
/// one or stand for something else. Globe-F stays with the menu: no line of `keymap.conf` can name it.
void agb_menu_keys(void) {
    AGB_POOL;
    for (NSMenuItem *top in NSApp.mainMenu.itemArray)
        for (NSMenuItem *item in top.submenu.itemArray)
            if (item.action == @selector(toggleFullScreen:) && (item.keyEquivalentModifierMask & NSEventModifierFlagCommand)) item.keyEquivalent = @"";
}
