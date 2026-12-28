// What the program needs from any Unix: signals, the wait of a windowless run, the terminal of `__attach`.

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

// A run without a window has no event queue to post to, so its threads wake the main one through a pipe.
static int g_wake[2] = {-1, -1};
static pthread_once_t g_wake_once = PTHREAD_ONCE_INIT;

static void open_wake(void) {
    if (pipe(g_wake) != 0) return;
    for (int i = 0; i < 2; i++) {
        fcntl(g_wake[i], F_SETFL, O_NONBLOCK);
        fcntl(g_wake[i], F_SETFD, FD_CLOEXEC);
    }
}

static volatile sig_atomic_t g_term;
/// Ends `agb_nap` too, also one that is about to begin or is on another thread.
static void on_term(int sig) {
    int err = errno;
    (void)sig;
    g_term = 1;
    if (write(g_wake[1], "", 1) < 0) {}
    errno = err;
}

/// Turns SIGTERM and SIGHUP into a normal exit, which saves the tree. A handler, unlike an ignored
/// signal, is not passed on to the shells.
void agb_watch_term(void) {
    pthread_once(&g_wake_once, open_wake);
    struct sigaction a = { .sa_handler = on_term };
    sigaction(SIGTERM, &a, NULL);
    sigaction(SIGHUP, &a, NULL);
}
uint64_t agb_term_asked(void) { return g_term != 0; }

uint64_t agb_wake(void) {
    pthread_once(&g_wake_once, open_wake);
    return write(g_wake[1], "", 1) == 1;
}

/// Sleeps until `agb_wake`, a signal, or `ms`.
void agb_nap(uint64_t ms) {
    pthread_once(&g_wake_once, open_wake);
    struct pollfd p = {.fd = g_wake[0], .events = POLLIN};
    char junk[64];
    if (poll(&p, 1, (int)(ms > 60000 ? 60000 : ms)) > 0) while (read(g_wake[0], junk, sizeof junk) > 0) {}
}

/// A wall-clock second in the time zone of this computer: the day since 1970, the month from 0, its day, the weekday
/// from Sunday, the hour and the minute. 0 when it cannot be told.
uint64_t agb_local_time(uint64_t s, int64_t *out, size_t cap) {
    time_t at = (time_t)s;
    struct tm t;
    if (cap < 6 || !localtime_r(&at, &t)) return 0;
    int64_t local = (int64_t)at + t.tm_gmtoff;
    out[0] = local / 86400;
    out[1] = t.tm_mon;
    out[2] = t.tm_mday;
    out[3] = t.tm_wday;
    out[4] = t.tm_hour;
    out[5] = t.tm_min;
    return 1;
}

// The terminal end of `agterm-blood __attach`, which shows a kept shell in the terminal it runs in.

static struct termios g_tty_before;
static bool g_tty_raw;

static void agb_winch(int sig) { (void)sig; }

/// Turns raw input on (1) or puts the terminal back (0). 0 when stdin is no terminal.
uint64_t agb_tty_raw(uint64_t on) {
    if (!on) {
        if (g_tty_raw) tcsetattr(0, TCSADRAIN, &g_tty_before);
        g_tty_raw = false;
        return 1;
    }
    if (tcgetattr(0, &g_tty_before) != 0) return 0;
    struct termios raw = g_tty_before;
    cfmakeraw(&raw);
    if (tcsetattr(0, TCSADRAIN, &raw) != 0) return 0;
    g_tty_raw = true;
    // No SA_RESTART: a resize has to end the wait below.
    struct sigaction sa = {.sa_handler = agb_winch};
    sigaction(SIGWINCH, &sa, NULL);
    return 1;
}

/// Columns in the low 16 bits, then rows, then width and height in pixels. 0 when unknown.
uint64_t agb_tty_size(void) {
    struct winsize w;
    if (ioctl(0, TIOCGWINSZ, &w) != 0) return 0;
    return (uint64_t)w.ws_col | (uint64_t)w.ws_row << 16 | (uint64_t)w.ws_xpixel << 32 | (uint64_t)w.ws_ypixel << 48;
}

/// Waits for stdin or `fd`. Bits: 1 stdin has input or ended, 2 `fd` has input or ended, 4 `fd` takes output.
uint64_t agb_wait_two(int32_t fd, uint64_t want_write, int32_t ms) {
    struct pollfd p[2] = {{.fd = 0, .events = POLLIN}, {.fd = fd, .events = POLLIN | (want_write ? POLLOUT : 0)}};
    if (poll(p, 2, ms) <= 0) return 0;
    const short in = POLLIN | POLLHUP | POLLERR | POLLNVAL;
    return (p[0].revents & in ? 1 : 0) | (p[1].revents & in ? 2 : 0) | (p[1].revents & POLLOUT ? 4 : 0);
}
