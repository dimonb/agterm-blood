// What the app asks the system about the programs in its panes: whose process is at the other end of a
// socket, which program holds a terminal, and the end of one that ignores its hangup. Also which build is in the app's bundle.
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

uint64_t agb_args_in(const uint8_t *raw, size_t size, uint64_t *out, size_t n);

/// The arguments of `pid`, each ended by a NUL, nil when they are not ours to read. `cut` says that some may be missing
/// (see `agb_args_in`).
static NSData *args_of(pid_t pid, bool *cut) {
    // As large as arguments get, since asking for their size first takes longer than reading them. An answer that fills
    // it has lost its start without a word. Only the pages in use take memory.
    enum { ROOM = 1 << 20 };
    static _Thread_local uint8_t *room;
    if (!room && !(room = malloc(ROOM))) return nil;
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t size = ROOM;
    if (sysctl(mib, 3, room, &size, NULL, 0) != 0 || size >= ROOM) return nil;
    uint64_t at[2] = {0};
    uint64_t length = agb_args_in(room, size, at, 2);
    if (cut) *cut = at[1] != 0;
    return length ? [NSData dataWithBytes:room + at[0] length:length] : nil;
}

static NSArray<NSString *> *argv_of(pid_t pid, bool *cut) {
    NSData *args = args_of(pid, cut);
    if (!args) return nil;
    NSMutableArray *out = [NSMutableArray array];
    for (const char *p = args.bytes, *end = p + args.length; p < end;) {
        size_t n = strlen(p);
        // An argument that is not UTF-8 cannot be typed back, and U+FFFD says so.
        [out addObject:[[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"\uFFFD"];
        p += n + 1;
    }
    return out;
}

/// Of a process group whose leader's arguments cannot be read: those of the leader's own child, since the others of a
/// pipeline are not what it runs. Once the leader is gone any of the group will do. The lowest pid first.
static NSData *args_of_group(pid_t leader) {
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PGRP, leader};
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0) return nil;
    NSMutableData *room = [NSMutableData dataWithLength:size + 32 * sizeof(struct kinfo_proc)];
    size = room.length;
    if (sysctl(mib, 4, room.mutableBytes, &size, NULL, 0) != 0) return nil;
    const struct kinfo_proc *all = room.bytes;
    size_t n = size / sizeof *all;
    bool led = false;
    for (size_t i = 0; i < n; i++) led |= all[i].kp_proc.p_pid == leader;
    for (pid_t last = 0;;) {
        pid_t next = 0;
        for (size_t i = 0; i < n; i++) {
            pid_t pid = all[i].kp_proc.p_pid;
            if (pid > last && pid != leader && (!led || all[i].kp_eproc.e_ppid == leader) && (!next || pid < next)) next = pid;
        }
        if (!next) return nil;
        NSData *args = args_of(next, NULL);
        if (args) return args;
        last = next;
    }
}

/// The arguments of the program in the foreground of `shell`'s terminal, each ended by a NUL. `parent`, 0 for this
/// process, is whose child the shell must be, so a pid used again names nothing. Returns their length, also when they
/// do not fit and nothing is written; 0 when they cannot be read.
uint64_t agb_running(uint64_t parent, uint64_t shell, uint8_t *out, size_t cap) {
    @autoreleasepool {
        struct proc_bsdinfo b;
        if (shell < 2 || !info_of((pid_t)shell, &b) || b.pbi_ppid != (parent ? parent : (uint64_t)getpid()) || b.e_tpgid < 2) return 0;
        NSData *args = args_of((pid_t)b.e_tpgid, NULL) ?: args_of_group((pid_t)b.e_tpgid);
        if (args.length <= cap) memcpy(out, args.bytes, args.length);
        return args.length;
    }
}

/// The version and the commit in the bundle this program runs from, with a line break between them, as its file has them
/// now: an update may have put another build there. Returns the length, 0 without a bundle.
uint64_t agb_build(uint8_t *out, size_t cap) {
    @autoreleasepool {
        NSURL *at = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Info.plist"];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:at error:nil];
        NSString *version = info[@"CFBundleShortVersionString"], *commit = info[@"GitCommit"];
        if (![version isKindOfClass:NSString.class] || !version.length) return 0;
        if (![commit isKindOfClass:NSString.class]) commit = @"";
        NSData *said = [[NSString stringWithFormat:@"%@\n%@", version, commit] dataUsingEncoding:NSUTF8StringEncoding];
        if (said.length > cap) return 0;
        memcpy(out, said.bytes, said.length);
        return said.length;
    }
}

/// The program in the foreground of `shell`'s terminal, as JSON: pid, start, argv, whether some of those may be missing
/// (`cut`), exe, cwd.
/// Returns the length, 0 when it cannot be read.
uint64_t agb_front(uint64_t shell, uint8_t *out, size_t cap) {
    @autoreleasepool {
        struct proc_bsdinfo b;
        if (shell < 2 || !info_of((pid_t)shell, &b) || b.e_tpgid < 2) return 0;
        pid_t pid = (pid_t)b.e_tpgid;
        bool cut = false;
        NSArray *argv = argv_of(pid, &cut);
        if (!argv) {
            // The group's leader ended, or its arguments are not ours to read: its oldest member stands in. `tree` is stricter
            // (see `args_of_group`), as agterm is; what is run again there is checked against the list of programs first.
            pid_t group[256];
            int n = proc_listpgrppids(pid, group, sizeof group);
            pid_t leader = pid;
            pid = 0;
            for (int i = 0; i < n && i < 256; i++)
                if (group[i] > 1 && group[i] != leader && (!pid || group[i] < pid) && argv_of(group[i], NULL)) pid = group[i];
            argv = pid ? argv_of(pid, &cut) : nil;
        }
        if (!argv || !info_of(pid, &b)) return 0;
        char exe[PROC_PIDPATHINFO_MAXSIZE] = {0};
        proc_pidpath(pid, exe, sizeof exe);
        struct proc_vnodepathinfo v;
        NSString *cwd = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, sizeof v) == (int)sizeof v ? @(v.pvi_cdir.vip_path) : nil;
        NSDictionary *said = @{ @"pid" : @(pid), @"start" : @(started(&b)), @"argv" : argv, @"exe" : @(exe) ?: @"", @"cut" : @(cut), @"cwd" : cwd ?: @"" };
        NSData *json = [NSJSONSerialization dataWithJSONObject:said options:0 error:nil];
        if (!json || json.length > cap) return 0;
        memcpy(out, json.bytes, json.length);
        return json.length;
    }
}
