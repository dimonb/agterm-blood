// Notifications, the Dock's badge, and sounds.
#import "agb.h"
#import <AppKit/AppKit.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>
#include <stdatomic.h>

/// macOS shows no banner of the app in front unless the center's delegate asks for it. That delegate belongs to
/// Blood's desktop library, which has no such answer, so it gets one here, before the library installs it.
void agb_banners(void) {
    AGB_POOL;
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
    uint64_t now = s == UNAuthorizationStatusDenied ? NV_NOTES_REFUSED : s == UNAuthorizationStatusNotDetermined ? NV_NOTES_UNASKED : NV_NOTES_ALLOWED;
    if (atomic_exchange(&g_allowed, now) == now || now != NV_NOTES_ALLOWED) return;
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

/// What macOS says about this app's notifications, one of `NV_NOTES_*`. The answer is asked
/// for each time and waited for up to `wait_ms`; without a wait it is the last one.
uint64_t agb_notes_allowed(uint64_t wait_ms) {
    AGB_POOL;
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
    AGB_POOL;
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
    if (atomic_load(&g_allowed) == NV_NOTES_ALLOWED) { [center addNotificationRequest:request withCompletionHandler:nil]; return 1; }
    if (!g_waiting) g_waiting = [NSMutableDictionary new];
    if (g_waiting.count < 64 || g_waiting[key]) g_waiting[key] = request;
    note_ask(center);
    return 1;
}

/// Takes back a notification that still waits for the user's answer.
void agb_note_drop(const uint8_t *name, size_t name_len) {
    AGB_POOL;
    [g_waiting removeObjectForKey:str(name, name_len)];
}

/// The number on the Dock icon. It outlives the process, so with `quitting` the call waits until macOS has it.
void agb_badge(uint64_t count, uint64_t quitting) {
    AGB_POOL;
    UNUserNotificationCenter *center = note_center();
    if (!center) return;
    g_badge = count;
    if (count && atomic_load(&g_allowed) != NV_NOTES_ALLOWED) { note_ask(center); return; }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [center setBadgeCount:(NSInteger)count withCompletionHandler:^(NSError *error) { dispatch_semaphore_signal(done); }];
    if (quitting) dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC));
}

/// Bounces the Dock icon once, or with `on` until the app is in front. In front it does nothing.
void agb_bounce(uint64_t on) {
    AGB_POOL;
    [NSApp requestUserAttention:on ? NSCriticalRequest : NSInformationalRequest];
}

/// Opens this app's page in System Settings ▸ Notifications.
void agb_notes_settings(void) {
    AGB_POOL;
    NSString *at = [@"x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" stringByAppendingString:NSBundle.mainBundle.bundleIdentifier ?: @""];
    NSURL *url = [NSURL URLWithString:at];
    if (url) [NSWorkspace.sharedWorkspace openURL:url];
}

/// Playing the first sound of a process can take most of a second, so it never happens on the UI thread.
uint64_t agb_sound(const uint8_t *name, size_t name_len, uint64_t play) {
    AGB_POOL;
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
