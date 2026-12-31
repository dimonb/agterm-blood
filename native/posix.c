// What the program needs from any Unix: signals, the wait of a windowless run, the terminal of `__attach`. And the part of
// the files for macOS that needs no Mac, so that it is tested everywhere.

#include "agb.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

uint64_t agb_hidden(void) {
    static int hidden = -1;
    if (hidden < 0) {
        const char *said = getenv("AGTERM_BLOOD_HIDDEN");
        hidden = said && strcmp(said, "1") == 0;
    }
    return (uint64_t)hidden;
}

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

static void *reap(void *pid) {
    while (waitpid((pid_t)(intptr_t)pid, NULL, 0) < 0 && errno == EINTR) {}
    return NULL;
}

/// Takes the end of the child `pid`, whenever it comes, so that no zombie is left. The caller waits only when the system has no
/// thread to give.
void agb_reap(uint64_t pid) {
    // 0 and 1 are no child, and `waitpid` takes 0 for any.
    if (pid < 2 || pid > INT32_MAX) return;
    pthread_attr_t a;
    pthread_t t;
    sigset_t all, was;
    // Signals stay with the threads that look for them.
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &was);
    bool begun = false;
    if (pthread_attr_init(&a) == 0) {
        pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
        begun = pthread_create(&t, &a, reap, (void *)(intptr_t)pid) == 0;
        pthread_attr_destroy(&a);
    }
    pthread_sigmask(SIG_SETMASK, &was, NULL);
    if (!begun) reap((void *)(intptr_t)pid);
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

/// Waits for `fd`, or for the reader of stdout to go. Bits: 1 stdout has no reader any more, 2 `fd` has input or ended.
uint64_t agb_wait_out(int32_t fd, int32_t ms) {
    struct pollfd p[2] = {{.fd = 1, .events = POLLHUP}, {.fd = fd, .events = POLLIN}};
    if (poll(p, 2, ms) <= 0) return 0;
    return (p[0].revents & (POLLHUP | POLLERR | POLLNVAL) ? 1 : 0) | (p[1].revents ? 2 : 0);
}

static const char *base_of(const char *s) {
    const char *slash = strrchr(s, '/');
    return slash ? slash + 1 : s;
}

/// The length of a program's name without its version: `python3.12` is the program `Python`.
static size_t bare(const char *name) {
    const size_t all = strlen(name);
    size_t n = all;
    for (;;) {
        size_t digits = 0;
        while (n && name[n - 1] >= '0' && name[n - 1] <= '9') n--, digits++;
        // A version has short numbers.
        if (!n || !digits || digits > 2) return all;
        if (name[n - 1] != '.') return n;
        n--;
    }
}

/// Whether `arg` is how the program at `path` is called, and no title that it gave itself.
static bool names(const char *arg, const char *path) {
    if (*arg == '-') arg++;
    if (strcmp(arg, path) == 0) return true;
    if (strchr(arg, ' ')) {
        if (strncmp(arg, "./", 2) == 0) arg++;
        size_t n = strlen(arg), m = strlen(path);
        return n < m && strcmp(path + m - n, arg) == 0 && (*arg == '/' || path[m - n - 1] == '/');
    }
    arg = base_of(arg);
    path = base_of(path);
    // macOS starts the shell that /private/var/select/sh names in the place of `sh`.
    if (strcmp(arg, "sh") == 0 && (strcmp(path, "bash") == 0 || strcmp(path, "dash") == 0 || strcmp(path, "zsh") == 0)) return true;
    size_t n = bare(arg);
    return n && n == bare(path) && strncasecmp(arg, path, n) == 0;
}

/// Finds the arguments in macOS's KERN_PROCARGS2: their number, the program's path, padding to 8 bytes, the arguments, and
/// right after them the environment, where tokens are, with nothing to tell the two apart. A program that writes a title
/// over its arguments leaves fewer of them than it had. So where the first one is no name of the program, or spaces follow
/// it, and it is a title (it has a space) or something like `NAME=value` follows, the first is all that is told. A program that
/// keeps its name and joins the arguments after it, or writes just its name over all of them, cannot be told from others. `out` gets where they start, and whether some
/// were left out so. Returns their length, each with its NUL, and 0 when there are none.
uint64_t agb_args_in(const uint8_t *raw, size_t size, uint64_t *out, size_t n) {
    int32_t argc = 0;
    if (size <= sizeof argc || n < 2) return 0;
    memcpy(&argc, raw, sizeof argc);
    if (argc < 1 || argc > 4096) return 0;
    const char *path = (const char *)raw + sizeof argc, *end = (const char *)raw + size;
    size_t taken = strnlen(path, (size_t)(end - path)) + 1;
    taken = (taken + 7) & ~(size_t)7;
    if (taken >= (size_t)(end - path)) return 0;
    const char *from = path + taken, *p = from;
    size_t first = 0;
    bool known = false, doubtful = false;
    for (int32_t i = 0; i < argc; i++) {
        size_t length = strnlen(p, (size_t)(end - p));
        if (length == (size_t)(end - p)) return 0;
        if (i == 0) {
            first = length + 1;
            known = names(p, path);
            doubtful = strchr(p, ' ') != NULL;
        } else {
            // Perl fills up with spaces behind its title.
            if (i == 1 && length > 1 && strspn(p, " ") == length) known = false;
            size_t name = strcspn(p, "= ");
            if (name && *p != '-' && p[name] == '=') doubtful = true;
        }
        p += length + 1;
    }
    out[0] = (uint64_t)(from - (const char *)raw);
    out[1] = !known && doubtful && argc > 1;
    return out[1] ? first : (uint64_t)(p - from);
}

/// Copies from the environment behind those arguments the variables that `names` has, each name ended by a NUL, as
/// `NAME=value` and a NUL. The environment ends at an empty text, as agterm has it: what follows is the system's own. `out` holds
/// at least `size` bytes, which is always enough. Of two with one name the first counts, as for the program itself. Returns the
/// length, 0 when nobody can tell where the environment starts.
uint64_t agb_env_in(const uint8_t *raw, size_t size, const uint8_t *names, size_t named, uint8_t *out, size_t room) {
    uint64_t at[2] = {0};
    uint64_t length = agb_args_in(raw, size, at, 2);
    if (!length || at[1] || room < size) return 0;
    const char *p = (const char *)raw + at[0] + length, *end = (const char *)raw + size;
    const char *want = (const char *)names, *last = want + named;
    size_t used = 0;
    // A program that wrote a shorter name over its arguments left empty ones.
    while (p < end && !*p) p++;
    while (p < end && *p) {
        size_t n = strnlen(p, (size_t)(end - p));
        // Cut off, so its value is not known.
        if (n == (size_t)(end - p)) break;
        const char *eq = memchr(p, '=', n);
        size_t name = eq ? (size_t)(eq - p) + 1 : 0;
        bool take = false;
        for (const char *w = want; name > 1 && w < last && !take;) {
            size_t len = strnlen(w, (size_t)(last - w));
            take = len + 1 == name && !memcmp(w, p, len);
            w += len + 1;
        }
        for (size_t k = 0; take && k < used; k += strlen((const char *)out + k) + 1) take = strncmp((const char *)out + k, p, name) != 0;
        if (take) {
            memcpy(out + used, p, n + 1);
            used += n + 1;
        }
        p += n + 1;
    }
    return used;
}

static bool ends(const char *host, size_t len, const char *with) {
    size_t n = strlen(with);
    return len >= n && !memcmp(host + len - n, with, n);
}

static uint64_t kind_v4(uint32_t a) {
    uint64_t kind = a >> 24 == 127 || a >> 24 == 10 || a >> 20 == 0xac1 || a >> 16 == 0xc0a8 || a >> 16 == 0xa9fe ? NV_HOST_NEAR : 0;
    return kind | (a >> 24 == 127 || a == 0 ? NV_HOST_LOOPBACK : 0);
}

static uint64_t kind_v6(const struct in6_addr *a) {
    const uint8_t *b = a->s6_addr;
    bool near = IN6_IS_ADDR_LOOPBACK(a) || IN6_IS_ADDR_LINKLOCAL(a) || (b[0] & 0xfe) == 0xfc;
    bool mapped = IN6_IS_ADDR_V4MAPPED(a) && (b[12] == 127 || !(b[12] | b[13] | b[14] | b[15]));
    return (near ? NV_HOST_NEAR : 0) | (IN6_IS_ADDR_LOOPBACK(a) || IN6_IS_ADDR_UNSPECIFIED(a) || mapped ? NV_HOST_LOOPBACK : 0);
}

/// Where a host is, as bits of `NV_HOST_*`: on this Mac or its network, so that plain http to it stays there, and on the loopback
/// of whoever opens it. For where WebKit goes: `pg_near` and `fp_loopback` say the same of an address before it is loaded, and a
/// test holds the two together. The host comes in small letters, an IPv6 address with its brackets or without.
uint64_t agb_host_kind(const uint8_t *text, size_t len) {
    const char *host = (const char *)text;
    if (len >= 2 && host[0] == '[' && host[len - 1] == ']') { host++; len -= 2; }
    if (!len) return 0;
    char bare[INET6_ADDRSTRLEN + 1];
    if (len < sizeof bare && !memchr(host, 0, len)) {
        struct in_addr four;
        struct in6_addr six;
        memcpy(bare, host, len);
        bare[len] = 0;
        if (inet_pton(AF_INET, bare, &four) == 1) return kind_v4(ntohl(four.s_addr));
        if (inet_pton(AF_INET6, bare, &six) == 1) return kind_v6(&six);
    }
    uint64_t kind = !memchr(host, '.', len) || ends(host, len, ".local") || ends(host, len, ".localhost") ? NV_HOST_NEAR : 0;
    size_t name = len - (host[len - 1] == '.');
    if ((name == 9 && !memcmp(host, "localhost", 9)) || ends(host, name, ".localhost")) kind |= NV_HOST_LOOPBACK;
    return kind;
}
