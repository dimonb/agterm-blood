// What the app asks the system about the programs in its panes: whose process is at the other end of a
// socket, which program holds a terminal, and the end of one that ignores its hangup.
#import <Foundation/Foundation.h>
#include <libproc.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/un.h>
#include <unistd.h>

/// The process serving the unix socket `fd` is connected to, 0 when unknown.
uint64_t agb_peer_pid(int32_t fd) {
    pid_t pid = 0;
    socklen_t len = sizeof pid;
    return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0 && pid > 0 ? (uint64_t)pid : 0;
}

static bool info_of(pid_t pid, struct proc_bsdinfo *b) {
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, b, sizeof *b) == (int)sizeof *b;
}

static uint64_t started(const struct proc_bsdinfo *b) { return b->pbi_start_tvsec * 1000000ull + b->pbi_start_tvusec; }

/// The child of `pid` that started last, 0 without one. `pid` 0 is this process.
uint64_t agb_child(uint64_t pid) {
    pid_t kids[4096];
    int n = proc_listchildpids(pid ? (pid_t)pid : getpid(), kids, sizeof kids);
    uint64_t best = 0, at = 0;
    for (int i = 0; i < n && i < 4096; i++) {
        struct proc_bsdinfo b;
        if (!info_of(kids[i], &b) || b.pbi_status == SZOMB) continue;
        if (!best || started(&b) >= at) { best = (uint64_t)kids[i]; at = started(&b); }
    }
    return best;
}

/// When `pid` started, 0 when there is no such process. With the pid it names one process for good.
uint64_t agb_started(uint64_t pid) {
    struct proc_bsdinfo b;
    return pid < 2 || !info_of((pid_t)pid, &b) || b.pbi_status == SZOMB ? 0 : started(&b);
}

/// Whether `pid` is still the process that started at `start`. `end` kills its whole group.
uint64_t agb_proc_alive(uint64_t pid, uint64_t start, uint64_t end) {
    struct proc_bsdinfo b;
    if (pid < 2 || !info_of((pid_t)pid, &b) || b.pbi_status == SZOMB || started(&b) != start) return 0;
    if (end && killpg((pid_t)b.pbi_pgid, SIGKILL) != 0) kill((pid_t)pid, SIGKILL);
    return 1;
}

static NSArray<NSString *> *argv_of(pid_t pid) {
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size < 5) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (sysctl(mib, 3, data.mutableBytes, &size, NULL, 0) != 0 || size < 5) return nil;
    const char *p = data.bytes, *end = p + size;
    int argc = 0;
    memcpy(&argc, p, sizeof argc);
    if (argc < 1 || argc > 4096) return nil;
    p += sizeof argc;
    while (p < end && *p) p++;
    while (p < end && !*p) p++;
    NSMutableArray *out = [NSMutableArray array];
    while (p < end && (int)out.count < argc) {
        size_t n = strnlen(p, (size_t)(end - p));
        // An argument that is not UTF-8 cannot be typed back, and U+FFFD says so.
        [out addObject:[[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"\uFFFD"];
        p += n + 1;
    }
    return (int)out.count == argc ? out : nil;
}

/// The program in the foreground of `shell`'s terminal, as JSON: pid, start, argv, exe, cwd.
/// Returns the length, 0 when it cannot be read.
uint64_t agb_front(uint64_t shell, uint8_t *out, size_t cap) {
    @autoreleasepool {
        struct proc_bsdinfo b;
        if (shell < 2 || !info_of((pid_t)shell, &b) || b.e_tpgid < 2) return 0;
        pid_t pid = (pid_t)b.e_tpgid;
        NSArray *argv = argv_of(pid);
        if (!argv) {
            // The group's leader ended, or its arguments are not ours to read: its oldest member stands in.
            pid_t group[256];
            int n = proc_listpgrppids(pid, group, sizeof group);
            pid_t leader = pid;
            pid = 0;
            for (int i = 0; i < n && i < 256; i++)
                if (group[i] > 1 && group[i] != leader && (!pid || group[i] < pid) && argv_of(group[i])) pid = group[i];
            argv = pid ? argv_of(pid) : nil;
        }
        if (!argv || !info_of(pid, &b)) return 0;
        char exe[PROC_PIDPATHINFO_MAXSIZE] = {0};
        proc_pidpath(pid, exe, sizeof exe);
        struct proc_vnodepathinfo v;
        NSString *cwd = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, sizeof v) == (int)sizeof v ? @(v.pvi_cdir.vip_path) : nil;
        NSDictionary *said = @{ @"pid" : @(pid), @"start" : @(started(&b)), @"argv" : argv, @"exe" : @(exe) ?: @"", @"cwd" : cwd ?: @"" };
        NSData *json = [NSJSONSerialization dataWithJSONObject:said options:0 error:nil];
        if (!json || json.length > cap) return 0;
        memcpy(out, json.bytes, json.length);
        return json.length;
    }
}
