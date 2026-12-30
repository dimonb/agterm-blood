// The keyboard: what a key types in the layout in use, the layouts, and the keys that the window library leaves out.
#import "agb.h"
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <objc/runtime.h>

uint64_t agb_held(NSEvent *event) {
    NSEventModifierFlags f = event.modifierFlags;
    return (f & NSEventModifierFlagCommand ? AGB_COMMAND : 0) | (f & NSEventModifierFlagShift ? AGB_SHIFT : 0) |
           (f & NSEventModifierFlagOption ? AGB_OPTION : 0) | (f & NSEventModifierFlagControl ? AGB_CONTROL : 0) | (event.isARepeat ? AGB_REPEAT : 0);
}

void agb_press(uint64_t host, uint64_t held, int64_t key, NSEvent *event) {
    // A key that went down.
    blood_ui_post_event(host, 7, held, key, event.keyCode);
}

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
    AGB_POOL;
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
    AGB_POOL;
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

/// Made-up layouts of a test run, in place of the user's. macOS has one layout for all apps, so a test may not touch it.
static NSDictionary<NSString *, NSString *> *g_own_layouts;
static NSString *g_own_layout;
static BOOL g_own_focus;
static BOOL g_layout_moved;

void agb_own_layouts(void) {
    AGB_POOL;
    if (g_own_layouts) return;
    g_own_layout = @"com.apple.keylayout.Russian";
    g_own_layouts = @{@"com.apple.keylayout.US" : @"U.S.", @"com.apple.keylayout.Russian" : @"Russian", @"com.apple.keylayout.German" : @"German"};
}

uint64_t agb_layout_test(uint64_t focus, const uint8_t *ident, size_t len) {
    AGB_POOL;
    if (!g_own_layouts) return 0;
    g_own_focus = focus != 0;
    if (len) g_own_layout = str(ident, len);
    g_layout_moved = YES;
    agb_end_wait();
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
    AGB_POOL;
    NSString *ident = g_own_layout;
    if (!g_own_layouts) {
        if (agb_hidden()) return agb_answer(nil);
        TISInputSourceRef source = TISCopyCurrentKeyboardInputSource();
        if (!source) return agb_answer(nil);
        ident = source_text(source, kTISPropertyInputSourceID);
        CFRelease(source);
    }
    return agb_answer([ident dataUsingEncoding:NSUTF8StringEncoding]);
}

uint64_t agb_layouts(void) {
    AGB_POOL;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (g_own_layouts) {
        for (NSString *ident in [g_own_layouts.allKeys sortedArrayUsingSelector:@selector(compare:)])
            [lines addObject:[NSString stringWithFormat:@"%@\t%@", ident, g_own_layouts[ident]]];
    } else if (!agb_hidden()) {
        for (id one in layout_sources()) {
            TISInputSourceRef source = (__bridge TISInputSourceRef)one;
            NSString *ident = source_text(source, kTISPropertyInputSourceID);
            if (ident) [lines addObject:[NSString stringWithFormat:@"%@\t%@", ident, source_text(source, kTISPropertyLocalizedName) ?: ident]];
        }
    }
    return agb_answer([[lines componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]);
}

uint64_t agb_layout_pick(const uint8_t *ident, size_t len) {
    AGB_POOL;
    NSString *want = str(ident, len);
    if (g_own_layouts) {
        if (!g_own_layouts[want]) return 0;
        g_own_layout = want;
        return 1;
    }
    if (agb_hidden()) return 0;
    for (id one in layout_sources()) {
        TISInputSourceRef source = (__bridge TISInputSourceRef)one;
        if ([source_text(source, kTISPropertyInputSourceID) isEqualToString:want]) return TISSelectInputSource(source) == noErr;
    }
    return 0;
}

uint64_t agb_layout_moved(void) {
    AGB_POOL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_layout_moved = YES;
        if (g_own_layouts || agb_hidden()) return;
        void (^moved)(void) = ^{ g_layout_moved = YES; };
        // Those of the app too: a window can stay the key window after the app is no longer in front.
        for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
                                          NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification])
            agb_wait_hears(NSNotificationCenter.defaultCenter, name, moved);
        for (NSString *name in @[(__bridge NSString *)kTISNotifySelectedKeyboardInputSourceChanged,
                                 (__bridge NSString *)kTISNotifyEnabledKeyboardInputSourcesChanged])
            agb_wait_hears(NSDistributedNotificationCenter.defaultCenter, name, moved);
    });
    BOOL moved = g_layout_moved;
    g_layout_moved = NO;
    return moved;
}

uint64_t agb_layout_focus(void) {
    AGB_POOL;
    if (g_own_layouts) return g_own_focus;
    if (!NSApp.isActive) return 0;
    for (NSWindow *w in NSApp.windows) if (w.isKeyWindow) return 1;
    return 0;
}

/// The window library knows the function keys up to F12 and leaves out the rest, F13 to F20. This puts a press of one in
/// its queue as the library would, under the code AppKit has for it. A page with the keyboard keeps its keys.
void agb_function_keys(void) {
    AGB_POOL;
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
            NSView *view = e.window ? agb_shell_view(e.window) : nil;
            uint64_t host = agb_drops_host(view);
            NSResponder *first = e.window.firstResponder;
            if (!host || (first != e.window && first != view)) return e;
            agb_press(host, agb_held(e), NSF13FunctionKey + i, e);
        }
        return e;
    }));
}
