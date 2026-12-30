// Tries `agb_rest` and `agb_text` of native/events.m without the app or a window: `make test-rest` (10 s, macOS). A thread says that
// there is output, again and again as soon as it was taken, as the reader of the shells does. No such wake may be lost, and a rest
// that only output ended may not have served anything else, or a key would wait for the next event.
#import <AppKit/AppKit.h>
#include <stdatomic.h>

uint64_t agb_rest(uint64_t ms);
uint64_t agb_text(void);
uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b) {
    (void)host, (void)kind, (void)mods, (void)a, (void)b;
    return 0;
}

static _Atomic bool g_due, g_over;
static _Atomic long g_said, g_served, g_inner;

static void say(void) {
    unsigned seed = 7;
    while (!g_over) {
        if (!g_due) {
            g_due = true;
            g_said++;
            // Not in a rest: the app is woken by what the main loop serves, as by an event.
            if (!agb_text()) dispatch_async(dispatch_get_main_queue(), ^{});
        }
        for (volatile int i = rand_r(&seed) % 3000; i > 0; i--) {}
    }
}

static void disturb(unsigned seed) {
    while (!g_over) {
        dispatch_async(dispatch_get_main_queue(), ^{
            // Now and then a loop inside of the loop, as a menu has, which takes output too and is not to be stopped by it.
            if (++g_served % 20) return;
            g_due = false;
            if (CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.001, false) == kCFRunLoopRunStopped) g_inner++;
        });
        usleep((useconds_t)(rand_r(&seed) % 2000));
    }
}

/// Without `others` nothing but the output ends a rest, so a lost wake is a rest that ends by time. The others would cover it up,
/// and are there for what they may not lose themselves.
static bool try_for(double seconds, bool others) {
    dispatch_group_t all = dispatch_group_create();
    dispatch_queue_t queue = dispatch_get_global_queue(0, 0);
    g_over = g_due = false;
    g_said = g_inner = 0;
    dispatch_group_async(all, queue, ^{ say(); });
    for (unsigned k = 0; others && k < 2; k++) dispatch_group_async(all, queue, ^{ disturb(k); });
    long ended[3] = {0}, taken = 0, hidden = 0;
    CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
    while (CFAbsoluteTimeGetCurrent() < end) {
        long before = g_served;
        uint64_t how = agb_rest(1000);
        ended[how]++;
        if (how == 2 && g_served != before) hidden++;
        if (g_due) { taken++; g_due = false; }
    }
    g_over = true;
    dispatch_group_wait(all, DISPATCH_TIME_FOREVER);
    while (agb_rest(0) != 1) {}
    printf("%s: %ld wakes, %ld taken after a rest; rests ended by output alone %ld, by something else %ld, by time %ld", others ? "with others" : "output alone",
           (long)g_said, taken, ended[2], ended[0], ended[1]);
    if (others) printf("; %ld hid something else, %ld inner loops stopped", hidden, (long)g_inner);
    printf("\n");
    return taken > 1000 && ended[2] > 1000 && ended[1] == 0 && hidden == 0 && g_inner == 0;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        [NSApp finishLaunching];
        bool alone = try_for(5, false), others = try_for(5, true);
        return alone && others ? 0 : 1;
    }
}
