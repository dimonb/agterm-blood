// What goes between native code and the app: the bytes a call answers with, the queue of what happens later, and the wait for
// events. Everything in `native/*.m` runs on the UI thread, save where a function says otherwise.
#import "agb.h"
#import <AppKit/AppKit.h>
#import <Network/Network.h>
#include <signal.h>
#include <stdatomic.h>

// MARK: - answers

/// What the last call that answers with bytes left. A plain pointer, as ARC keeps none for each thread: the app makes all
/// these calls on its UI thread, but tests run on several.
static _Thread_local CFDataRef t_answer;

/// Leaves `data` for `agb_take` in place of what was there, nil for nothing. Returns its size.
uint64_t agb_answer(NSData *data) {
    if (t_answer) CFRelease(t_answer);
    t_answer = data.length ? CFBridgingRetain(data) : NULL;
    return data.length;
}

void agb_give(const uint8_t *data, size_t len) {
    AGB_POOL;
    agb_answer([NSData dataWithBytes:data length:len]);
}

/// The answer, which is then gone from there. nil without one.
NSData *agb_take_answer(void) {
    NSData *data = CFBridgingRelease(t_answer);
    t_answer = NULL;
    return data;
}

/// The answer, which stays there.
NSData *agb_left_answer(void) { return (__bridge NSData *)t_answer; }

static size_t copy_out(NSData *data, uint8_t *out, size_t cap) {
    if (data.length && data.length <= cap) memcpy(out, data.bytes, data.length);
    return data.length;
}

/// Hands the answer over and returns its size. It is gone afterwards, also when it did not fit and nothing was copied.
uint64_t agb_take(uint8_t *out, size_t cap) {
    AGB_POOL;
    return copy_out(agb_take_answer(), out, cap);
}

// MARK: - events

static NSMutableArray<NSData *> *g_events;
/// The window that each of them woke, and with what.
static NSMutableArray<NSArray<NSNumber *> *> *g_wakes;
/// How many at the end of the queue are of `agterm.emit`. All others go before them: a click must not wait for what a page sends.
static NSUInteger g_emits;

/// Queues an event and wakes the app with `wake` on `host`.
void agb_post(uint64_t host, uint64_t wake, NSDictionary *event) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:event options:0 error:nil];
    if (!data) return;
    if (!g_events) { g_events = [NSMutableArray new]; g_wakes = [NSMutableArray new]; }
    NSUInteger at = g_events.count;
    if ([event[@"kind"] isEqual:@"emits"]) g_emits++;
    else at -= g_emits;
    [g_events insertObject:data atIndex:at];
    [g_wakes insertObject:@[ @(host), @(wake) ] atIndex:at];
    if (host) blood_ui_post_event(host, wake, 0, 0, 0);
}

uint64_t agb_events(void) { return g_events.count; }

/// Copies the next event out. Returns its size, 0 when there is none; one larger than `out` stays queued.
size_t agb_event(uint8_t *out, size_t cap) {
    AGB_POOL;
    NSData *e = g_events.firstObject;
    if (!e) return 0;
    size_t n = copy_out(e, out, cap);
    if (n > cap) return n;
    if (g_emits == g_events.count) g_emits--;
    [g_events removeObjectAtIndex:0];
    [g_wakes removeObjectAtIndex:0];
    return n;
}

/// Wakes the app once more for the events that a turn of the loop left: their own wakes may have been taken together with the others.
/// A window that closed meanwhile takes none.
void agb_events_left(void) {
    AGB_POOL;
    for (NSArray<NSNumber *> *w in g_wakes) if (blood_ui_post_event(w[0].unsignedLongLongValue, w[1].unsignedLongLongValue, 0, 0, 0)) return;
}

// MARK: - the wait for events

/// Sleeps in the main run loop, where events, wakes and timers arrive as ever, and returns 1 if `ms` passed without any.
/// AppKit's own wait does the same with much more around it. Whatever ended this one is still to be taken from AppKit.
uint64_t agb_rest(uint64_t ms) {
    @autoreleasepool { return CFRunLoopRunInMode(kCFRunLoopDefaultMode, (double)ms / 1000.0, true) == kCFRunLoopRunTimedOut; }
}

void agb_end_wait(void) {
    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                   windowNumber:0 context:nil subtype:0 data1:0 data2:0];
    [NSApp postEvent:wake atStart:NO];
}

void agb_wait_hears(NSNotificationCenter *center, NSNotificationName name, void (^then)(void)) {
    [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        if (then) then();
        agb_end_wait();
    }];
}

/// Lets SIGTERM and SIGHUP end the wait for events, `agb_rest` as well as AppKit's own. Their handler, `agb_watch_term`,
/// may not call AppKit; a dispatch source hears of the signal beside it.
void agb_term_wakes(void) {
    static dispatch_source_t sources[2];
    const int signals[2] = {SIGTERM, SIGHUP};
    for (int i = 0; i < 2; i++) {
        if (sources[i]) continue;
        sources[i] = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)signals[i], 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(sources[i], ^{ agb_end_wait(); });
        dispatch_resume(sources[i]);
    }
}

/// The last event taken from AppKit's queue. Kept, so that no later one gets its address.
static NSEvent *g_taken;
void agb_taken_mark(void) {
    AGB_POOL;
    g_taken = NSApp.currentEvent;
}
/// Whether an event was taken since `agb_taken_mark`. Polling one window takes the events of all.
uint64_t agb_taken_more(void) {
    AGB_POOL;
    return NSApp.currentEvent != g_taken;
}

BOOL agb_spin(BOOL *done, NSTimeInterval seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!*done && end.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return *done;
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
