// What the app asks the system about the programs in its panes: whose process is at the other end of a
// socket, which program holds a terminal, and the end of one that ignores its hangup. Also which build is in the app's bundle.
#import "agb.h"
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

/// The child of `pid` that started last, 0 without one. `pid` 0 is this process, of whose children only those count that lead
/// a terminal of their own: git and what `kp_detach` starts can be there beside the shell of a pane.
uint64_t agb_child(uint64_t pid) {
    static const uint32_t LEADS = PROC_FLAG_SLEADER | PROC_FLAG_CTTY;
    pid_t kids[4096];
    int n = proc_listchildpids(pid ? (pid_t)pid : getpid(), kids, sizeof kids);
    uint64_t best = 0, at = 0;
    for (int i = 0; i < n && i < 4096; i++) {
        struct proc_bsdinfo b;
        if (!info_of(kids[i], &b) || b.pbi_status == SZOMB) continue;
        if (!pid && (b.pbi_flags & LEADS) != LEADS) continue;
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
uint64_t agb_env_in(const uint8_t *raw, size_t size, const uint8_t *names, size_t named, uint8_t *out, size_t room);

/// What KERN_PROCARGS2 says of `pid`, good until the next call on this thread. NULL when it is not ours to read.
static const uint8_t *raw_of(pid_t pid, size_t *size) {
    // As large as arguments get, since asking for their size first takes longer than reading them. An answer that fills
    // it has lost its start without a word. Only the pages in use take memory.
    enum { ROOM = 1 << 20 };
    static _Thread_local uint8_t *room;
    if (!room && !(room = malloc(ROOM))) return NULL;
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    *size = ROOM;
    return sysctl(mib, 3, room, size, NULL, 0) == 0 && *size < ROOM ? room : NULL;
}

/// The arguments in what `raw_of` said, each ended by a NUL, nil without any. `cut` says that some may be missing (see
/// `agb_args_in`).
static NSData *args_at(const uint8_t *room, size_t size, bool *cut) {
    uint64_t at[2] = {0};
    uint64_t length = room ? agb_args_in(room, size, at, 2) : 0;
    if (cut) *cut = at[1] != 0;
    return length ? [NSData dataWithBytes:room + at[0] length:length] : nil;
}

/// The arguments of `pid`, nil when they are not ours to read.
static NSData *args_of(pid_t pid, bool *cut) {
    size_t size = 0;
    const uint8_t *room = raw_of(pid, &size);
    return args_at(room, size, cut);
}

/// The texts in `data`, each ended by a NUL.
static NSArray<NSString *> *texts_in(NSData *data) {
    NSMutableArray *out = [NSMutableArray array];
    for (const char *p = data.bytes, *end = p + data.length; p < end;) {
        size_t n = strlen(p);
        // A text that is not UTF-8 cannot be typed back, and U+FFFD says so.
        [out addObject:[[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"\uFFFD"];
        p += n + 1;
    }
    return out;
}

/// The arguments of `pid`, and in `env` those of the variables it was started with that `names` has, each name ended by a NUL,
/// as `NAME=value`. Both are of one moment, since a program can become another. No other variable leaves this function: there
/// are tokens among them. macOS tells none for its own programs.
static NSArray<NSString *> *argv_of(pid_t pid, const uint8_t *names, size_t named, bool *cut, NSArray<NSString *> **env) {
    size_t size = 0;
    const uint8_t *room = raw_of(pid, &size);
    NSData *args = args_at(room, size, cut);
    if (!args) return nil;
    *env = @[];
    if (named) {
        NSMutableData *out = [NSMutableData dataWithLength:size];
        out.length = agb_env_in(room, size, names, named, out.mutableBytes, size);
        *env = texts_in(out);
    }
    return texts_in(args);
}

/// What the system knows of the processes that `what` and `which` name, nil when it does not say.
static NSData *procs(int what, int which) {
    int mib[4] = {CTL_KERN, KERN_PROC, what, which};
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0) return nil;
    NSMutableData *room = [NSMutableData dataWithLength:size + 32 * sizeof(struct kinfo_proc)];
    size = room.length;
    if (sysctl(mib, 4, room.mutableBytes, &size, NULL, 0) != 0) return nil;
    room.length = size;
    return room;
}

/// The directory a process is in, nil when that is not ours to read.
static NSString *cwd_of(pid_t pid) {
    struct proc_vnodepathinfo v;
    return proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, sizeof v) == (int)sizeof v ? @(v.pvi_cdir.vip_path) : nil;
}

/// Adds to `ours` all that its processes have started.
static void with_children(NSMutableIndexSet *ours, NSData *data) {
    const struct kinfo_proc *all = data.bytes;
    size_t n = data.length / sizeof *all;
    for (bool more = true; more;) {
        more = false;
        for (size_t i = 0; i < n; i++) {
            NSUInteger pid = (NSUInteger)all[i].kp_proc.p_pid;
            if ([ours containsIndex:pid] || ![ours containsIndex:(NSUInteger)all[i].kp_eproc.e_ppid]) continue;
            [ours addIndex:pid];
            more = true;
        }
    }
}

/// The directories that the programs of a pane are in, as the kernel has them: first that of the one in the foreground,
/// empty when unknown. The shells in tmux and its like are no children of the pane's shell but of a server that all the
/// panes share, so with one in the foreground the programs under every process of its name count.
NSArray<NSString *> *agb_dirs_of(uint64_t shell) {
    struct proc_bsdinfo b;
    if (shell < 2 || !info_of((pid_t)shell, &b)) return @[];
    pid_t front = (pid_t)b.e_tpgid;
    NSData *data = procs(KERN_PROC_ALL, 0);
    const struct kinfo_proc *all = data.bytes;
    size_t n = data.length / sizeof *all;
    NSMutableIndexSet *ours = [NSMutableIndexSet indexSetWithIndex:(NSUInteger)shell];
    with_children(ours, data);
    const char *shared = NULL;
    for (size_t i = 0; i < n; i++) {
        const char *name = all[i].kp_proc.p_comm;
        if (all[i].kp_eproc.e_pgid != front || ![ours containsIndex:(NSUInteger)all[i].kp_proc.p_pid]) continue;
        if (!strcmp(name, "tmux") || !strcmp(name, "screen") || !strcmp(name, "zellij")) shared = name;
    }
    if (shared) {
        for (size_t i = 0; i < n; i++) if (!strcmp(all[i].kp_proc.p_comm, shared)) [ours addIndex:(NSUInteger)all[i].kp_proc.p_pid];
        with_children(ours, data);
    }
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithObject:(front > 1 ? cwd_of(front) : nil) ?: @""];
    [ours enumerateIndexesUsingBlock:^(NSUInteger pid, BOOL *stop) {
        NSString *dir = cwd_of((pid_t)pid);
        if (dir.length) [out addObject:dir];
    }];
    return out;
}

/// The directories of the programs in the foreground of `shell`'s terminal, each ended by a NUL: a program before those that it
/// started. Nothing while the shell itself is there.
uint64_t agb_front_dirs(uint64_t shell) {
    @autoreleasepool {
        struct proc_bsdinfo b;
        if (shell < 2 || !info_of((pid_t)shell, &b) || b.e_tpgid < 2 || b.e_tpgid == b.pbi_pgid) return agb_answer(nil);
        NSData *data = procs(KERN_PROC_PGRP, (int)b.e_tpgid);
        const struct kinfo_proc *all = data.bytes;
        size_t n = data.length / sizeof *all;
        NSMutableIndexSet *left = [NSMutableIndexSet new];
        for (size_t i = 0; i < n; i++) [left addIndex:(NSUInteger)all[i].kp_proc.p_pid];
        NSMutableData *out = [NSMutableData new];
        // Each round takes those whose parent is out already or is none of them; of processes in a ring, none.
        for (bool more = true; more;) {
            more = false;
            NSIndexSet *before = [left copy];
            for (size_t i = 0; i < n; i++) {
                NSUInteger pid = (NSUInteger)all[i].kp_proc.p_pid;
                if (![left containsIndex:pid] || [before containsIndex:(NSUInteger)all[i].kp_eproc.e_ppid]) continue;
                [left removeIndex:pid];
                more = true;
                NSString *dir = cwd_of((pid_t)pid);
                if (!dir.length) continue;
                [out appendData:[dir dataUsingEncoding:NSUTF8StringEncoding]];
                [out appendBytes:"" length:1];
            }
        }
        return agb_answer(out.length ? out : nil);
    }
}

/// Of a process group whose leader's arguments cannot be read: those of the leader's own child, since the others of a
/// pipeline are not what it runs. Once the leader is gone any of the group will do. The lowest pid first.
static NSData *args_of_group(pid_t leader) {
    NSData *data = procs(KERN_PROC_PGRP, leader);
    const struct kinfo_proc *all = data.bytes;
    size_t n = data.length / sizeof *all;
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
/// process, is whose child the shell must be, so a pid used again names nothing. Nothing when they cannot be read.
uint64_t agb_running(uint64_t parent, uint64_t shell) {
    @autoreleasepool {
        struct proc_bsdinfo b;
        if (shell < 2 || !info_of((pid_t)shell, &b) || b.pbi_ppid != (parent ? parent : (uint64_t)getpid()) || b.e_tpgid < 2) return agb_answer(nil);
        return agb_answer(args_of((pid_t)b.e_tpgid, NULL) ?: args_of_group((pid_t)b.e_tpgid));
    }
}

/// The version and the commit in the bundle this program runs from, with a line break between them, as its file has them
/// now: an update may have put another build there. Nothing without a bundle.
uint64_t agb_build(void) {
    @autoreleasepool {
        NSURL *at = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Info.plist"];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:at error:nil];
        NSString *version = info[@"CFBundleShortVersionString"], *commit = info[@"GitCommit"];
        if (![version isKindOfClass:NSString.class] || !version.length) return agb_answer(nil);
        if (![commit isKindOfClass:NSString.class]) commit = @"";
        return agb_answer([[NSString stringWithFormat:@"%@\n%@", version, commit] dataUsingEncoding:NSUTF8StringEncoding]);
    }
}

/// The program in the foreground of `shell`'s terminal, as JSON: pid, start, argv, whether some of those may be missing
/// (`cut`), exe, cwd, and in `env` those of its variables that `names` has, each name ended by a NUL. Nothing when it cannot
/// be read.
uint64_t agb_front(uint64_t shell, const uint8_t *names, size_t named) {
    @autoreleasepool {
        struct proc_bsdinfo b;
        if (shell < 2 || !info_of((pid_t)shell, &b) || b.e_tpgid < 2) return agb_answer(nil);
        pid_t pid = (pid_t)b.e_tpgid;
        bool cut = false;
        NSArray *env = @[], *argv = argv_of(pid, names, named, &cut, &env);
        if (!argv) {
            // The group's leader ended, or its arguments are not ours to read: its oldest member stands in. `tree` is stricter
            // (see `args_of_group`), as agterm is; what is run again there is checked against the list of programs first.
            pid_t group[256];
            int n = proc_listpgrppids(pid, group, sizeof group);
            pid_t leader = pid;
            pid = 0;
            for (int i = 0; i < n && i < 256; i++)
                if (group[i] > 1 && group[i] != leader && (!pid || group[i] < pid) && args_of(group[i], NULL)) pid = group[i];
            argv = pid ? argv_of(pid, names, named, &cut, &env) : nil;
        }
        if (!argv || !info_of(pid, &b)) return agb_answer(nil);
        char exe[PROC_PIDPATHINFO_MAXSIZE] = {0};
        proc_pidpath(pid, exe, sizeof exe);
        NSString *cwd = cwd_of(pid);
        NSDictionary *said = @{ @"pid" : @(pid), @"start" : @(started(&b)), @"argv" : argv, @"exe" : @(exe) ?: @"", @"cut" : @(cut), @"cwd" : cwd ?: @"", @"env" : env };
        return agb_answer([NSJSONSerialization dataWithJSONObject:said options:0 error:nil]);
    }
}
