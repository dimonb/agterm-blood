// The files that pages show. The most of it is about those that a program in a terminal or the writer of a page named: whether
// they may be looked at, and what is in them. It needs nothing of AppKit, and of the other native files only the answers and
// `agb_dirs_of`.
#import "agb.h"
#import <CoreServices/CoreServices.h>
#import <ImageIO/ImageIO.h>
#include <copyfile.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

/// One of `NV_CHECK_*`.
uint64_t agb_file_check(const uint8_t *file, size_t file_len, const uint8_t *dir, size_t dir_len) {
    AGB_POOL;
    NSString *f = [NSURL fileURLWithPath:str(file, file_len)].URLByResolvingSymlinksInPath.path;
    if (![[NSFileManager.defaultManager attributesOfItemAtPath:f error:nil].fileType isEqual:NSFileTypeRegular]) return NV_CHECK_FILE;
    if (dir_len == 0) return NV_CHECK_FINE;
    NSString *d = [NSURL fileURLWithPath:str(dir, dir_len)].URLByResolvingSymlinksInPath.path;
    BOOL folder = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:d isDirectory:&folder] || !folder) return NV_CHECK_FOLDER;
    if ([d isEqual:@"/"] || [d isEqual:NSHomeDirectory().stringByResolvingSymlinksInPath]) return NV_CHECK_WIDE;
    return [f hasPrefix:[d stringByAppendingString:@"/"]] ? NV_CHECK_FINE : NV_CHECK_OUTSIDE;
}

/// The kind of picture that the first bytes of a file say it is, nil for any that pages do not show.
NSString *agb_picture_kind(NSData *d) {
    const uint8_t *b = d.bytes;
    if (d.length >= 8 && !memcmp(b, "\x89PNG\r\n\x1a\n", 8)) return @"png";
    if (d.length >= 3 && !memcmp(b, "\xff\xd8\xff", 3)) return @"jpeg";
    if (d.length >= 6 && (!memcmp(b, "GIF87a", 6) || !memcmp(b, "GIF89a", 6))) return @"gif";
    if (d.length >= 12 && !memcmp(b, "RIFF", 4) && !memcmp(b + 8, "WEBP", 4)) return @"webp";
    return nil;
}

BOOL agb_is_pdf(NSData *d) { return d.length >= 5 && !memcmp(d.bytes, "%PDF-", 5); }

// MARK: - files that a program named

/// A program in a terminal names the paths below, so finding out about one must not mount a disk, wait for a server or
/// fetch a file. Every step of a path is compared with the mounted disks before anything asks it, and links are followed
/// here, one at a time: the system would follow one into an auto-mounted folder without a word.
typedef struct {
    /// May be read.
    BOOL ok;
    /// Not `ok`, and nobody knows in which folder.
    BOOL lost;
    /// The folder it is mounted in, if it is not `ok`: by its path and by the other path it may have; `st_ino` 0 for none.
    struct stat in[2];
} Mount;

typedef struct {
    struct statfs *all;
    Mount *each;
    int count;
} Mounts;

static BOOL mount_own(const struct statfs *f) { return (f->f_flags & MNT_LOCAL) && strcmp(f->f_fstypename, "autofs") != 0; }

/// The disk of the user's files is part of / under a second path: /Volumes and /System/Volumes/Data/Volumes are one folder.
static const char *kData = "/System/Volumes/Data";
static const char *short_path(const char *p) {
    size_t n = strlen(kData);
    return !strncmp(p, kData, n) && p[n] == '/' ? p + n : p;
}

/// Whether `path` is the folder `top` or in it.
static BOOL is_under(const char *path, const char *top) {
    path = short_path(path);
    top = short_path(top);
    size_t n = strlen(top);
    return !strncmp(path, top, n) && (!path[n] || path[n] == '/');
}

/// `agb_mount_test`.
static NSString *g_pretend;

/// `trusted`: a real path that somebody else than a program in a terminal chose, or nil. The disks it leads over may be read,
/// also those of another machine.
static Mounts mounts_now(NSString *trusted) {
    Mounts m = {0};
    int n = getfsstat(NULL, 0, MNT_NOWAIT);
    if (n <= 0) return m;
    // Another disk may come between the two calls.
    size_t room = (size_t)n + 16;
    m.all = calloc(room + 1, sizeof *m.all);
    m.each = calloc(room + 1, sizeof *m.each);
    if (!m.all || !m.each) return m;
    m.count = MAX(0, getfsstat(m.all, (int)(room * sizeof *m.all), MNT_NOWAIT));
    if (g_pretend) strlcpy(m.all[m.count++].f_mntonname, g_pretend.fileSystemRepresentation, sizeof m.all->f_mntonname);
    for (int i = 0; i < m.count; i++) m.each[i].ok = mount_own(&m.all[i]) || (trusted && is_under(trusted.fileSystemRepresentation, m.all[i].f_mntonname));
    for (int i = 0; i < m.count; i++) {
        if (m.each[i].ok) continue;
        // One inside another such disk is never reached, and asking for its folder would ask that disk.
        const char *on = m.all[i].f_mntonname;
        BOOL within = NO;
        for (int k = 0; k < m.count; k++) if (k != i && !m.each[k].ok && strcmp(short_path(on), short_path(m.all[k].f_mntonname)) != 0 && is_under(on, m.all[k].f_mntonname)) within = YES;
        if (within) continue;
        NSString *folder = str((const uint8_t *)on, strlen(on)).stringByDeletingLastPathComponent;
        if (!folder.length || lstat(folder.fileSystemRepresentation, &m.each[i].in[0]) != 0) {
            m.each[i].in[0].st_ino = 0;
            m.each[i].lost = YES;
        }
        // A disk on /opt is in / by one path and in /System/Volumes/Data by the other, and these are two folders.
        NSString *other = short_path(on) != on ? str((const uint8_t *)short_path(on), strlen(short_path(on))).stringByDeletingLastPathComponent
                                               : [@(kData) stringByAppendingString:folder];
        if (lstat(other.fileSystemRepresentation, &m.each[i].in[1]) != 0) m.each[i].in[1].st_ino = 0;
    }
    return m;
}

static void mounts_free(Mounts *m) { free(m->all); free(m->each); }

/// Whether a device is a disk that may be read. One that is not in the list is not.
static BOOL own_device(const Mounts *m, dev_t dev) {
    for (int i = 0; i < m->count; i++) if (m->all[i].f_fsid.val[0] == dev) return m->each[i].ok;
    return NO;
}

/// Whether two names are one to a disk that does not tell upper from lower case, nor the ways to write an accent. More names are
/// one here than on some disks, which only refuses more.
static BOOL same_name(NSString *a, NSString *b) {
    NSString *(^plain)(NSString *) = ^(NSString *s) {
        // Folding alone leaves a few letters as they are that a disk takes for others, such as U+1C80 for the Cyrillic ve.
        NSString *upper = s.decomposedStringWithCanonicalMapping.uppercaseString;
        return [upper stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil].decomposedStringWithCanonicalMapping;
    };
    return [plain(a) isEqualToString:plain(b)];
}

/// Whether another machine's disk is mounted as `name` in the folder `in`: even asking what it is would ask the server. By the
/// folder itself and not by its path, since one folder has several.
static BOOL foreign_mount(const Mounts *m, const struct stat *in, NSString *name) {
    for (int i = 0; i < m->count; i++) {
        if (m->each[i].ok) continue;
        BOOL here = m->each[i].lost;
        for (int k = 0; k < 2; k++) {
            const struct stat *at = &m->each[i].in[k];
            if (at->st_ino && at->st_ino == in->st_ino && at->st_dev == in->st_dev) here = YES;
        }
        const char *on = m->all[i].f_mntonname;
        if (here && same_name(str((const uint8_t *)on, strlen(on)).lastPathComponent, name)) return YES;
    }
    return NO;
}

/// Has the app believe that a disk of another machine is mounted at a folder. Tests only.
void agb_mount_test(const uint8_t *path, size_t path_len) { g_pretend = path_len ? str(path, path_len) : nil; }

/// Names in / that stand for something else than a folder: a file by its number on any disk, or another way to look up a path.
static BOOL magic_root(NSString *name) {
    for (NSString *m in @[ @".vol", @".file", @".nofollow", @".resolve" ]) if (same_name(name, m)) return YES;
    return NO;
}

static void fetch_again(int *was) { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, *was); }

static int fetch_nothing(void) {
    int was = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD);
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    return was;
}

/// To the end of the block this thread fetches no file and no folder that is not on this Mac: such a call fails instead.
#define OFFLINE __attribute__((cleanup(fetch_again), unused)) int fetches = fetch_nothing()

/// Where a walk did not go on, for a disk that may not be read or a folder not on this Mac: that place, and the whole path by
/// way of it, whose rest nobody looked at.
typedef struct { NSString *top, *path; } Halt;

static int halted(Halt *halt, int why, NSString *top, NSArray<NSString *> *rest) {
    if (halt) {
        halt->top = halt->path = top;
        for (NSString *name in rest.reverseObjectEnumerator) if (name.length && ![name isEqualToString:@"."]) halt->path = [halt->path stringByAppendingFormat:@"/%@", name];
    }
    return why;
}

/// The names in a path, the last one first. The slash is found as a character of its own: for `componentsSeparatedByString:` one
/// with a combining character behind it is another letter, and a mounted disk and the first name on it would be one name.
static NSArray<NSString *> *names_in(NSString *path) {
    return [path componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]].reverseObjectEnumerator.allObjects;
}

static BOOL rooted(NSString *path) { return path.length && [path characterAtIndex:0] == '/'; }

/// What is at `path`, behind its links. `real` is where that is, with no link left in it. Under `OFFLINE` only.
static int walk_to(NSString *path, const Mounts *m, NSString **real, struct stat *st, Halt *halt) {
    if (!rooted(path) || path.length > PATH_MAX) return LI_MISSING;
    NSMutableArray<NSString *> *rest = [names_in(path) mutableCopy];
    NSString *at = @"";
    int links = 0;
    // The folder `at` is, for `foreign_mount`.
    struct stat here;
    BOOL known = NO;
    while (rest.count) {
        NSString *name = rest.lastObject;
        [rest removeLastObject];
        if (!name.length || [name isEqualToString:@"."]) continue;
        if ([name isEqualToString:@".."]) {
            at = at.length ? [at substringToIndex:[at rangeOfString:@"/" options:NSBackwardsSearch | NSLiteralSearch].location] : @"";
            known = NO;
            continue;
        }
        if (!at.length && magic_root(name)) return LI_BARRED;
        NSString *next = [NSString stringWithFormat:@"%@/%@", at, name];
        const char *file = next.UTF8String;
        if (!file || strlen(file) >= PATH_MAX) return LI_MISSING;
        if (!known && lstat(at.length ? at.UTF8String : "/", &here) != 0) return LI_MISSING;
        known = YES;
        if (foreign_mount(m, &here, name)) return halted(halt, LI_BARRED, next, rest);
        if (lstat(file, st) != 0) return errno == EDEADLK ? halted(halt, LI_AWAY, next, rest) : LI_MISSING;
        if (!own_device(m, st->st_dev)) return halted(halt, LI_BARRED, next, rest);
        if (S_ISLNK(st->st_mode)) {
            char to[PATH_MAX];
            ssize_t n = readlink(file, to, sizeof to - 1);
            if (n <= 0 || ++links > 32) return LI_MISSING;
            to[n] = 0;
            NSString *target = [NSString stringWithUTF8String:to];
            if (!target) return LI_MISSING;
            [rest addObjectsFromArray:names_in(target)];
            if (rooted(target)) { at = @""; known = NO; }
            continue;
        }
        // The system would refuse the next step, but `..` is taken here.
        if (!S_ISDIR(st->st_mode) && rest.count) return LI_MISSING;
        // Looking into a folder of iCloud that is not on this Mac yet would fetch its list.
        if ((st->st_flags & SF_DATALESS) && rest.count) return halted(halt, LI_AWAY, next, rest);
        at = next;
        here = *st;
    }
    if (!at.length) at = @"/";
    if (lstat(at.UTF8String, st) != 0) return LI_MISSING;
    if (real) *real = at;
    if (st->st_flags & SF_DATALESS) return halted(halt, LI_AWAY, at, @[]);
    if (S_ISDIR(st->st_mode)) return LI_FOLDER;
    return S_ISREG(st->st_mode) ? LI_FILE : LI_OTHER;
}

static int walk(NSString *path, const Mounts *m, NSString **real, struct stat *st) { return walk_to(path, m, real, st, NULL); }

uint64_t agb_path_look(const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        OFFLINE;
        Mounts m = mounts_now(nil);
        struct stat st;
        int is = walk(str(path, path_len), &m, NULL, &st);
        mounts_free(&m);
        return (uint64_t)is;
    }
}

/// The directory to go by when a program of the pane with this shell says that it is in `path`. A folder on a disk of this Mac
/// is taken at its word: 1. On any other disk a program of the pane has to be there by what the kernel says, and nothing asks
/// that disk: then the answer is the kernel's path. Where a link on that disk hides which folder is meant, it is that of the
/// program in the foreground. Otherwise 0.
uint64_t agb_dir_told(uint64_t shell, const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        OFFLINE;
        Mounts m = mounts_now(nil);
        struct stat st;
        Halt halt = {0};
        int is = walk_to(str(path, path_len), &m, NULL, &st, &halt);
        mounts_free(&m);
        agb_answer(nil);
        if (is == LI_FOLDER) return 1;
        if (!halt.path) return 0;
        NSArray<NSString *> *dirs = agb_dirs_of(shell);
        NSString *in = nil;
        // `fileSystemRepresentation` throws at a path that is too long.
        const char *said = short_path(halt.path.UTF8String);
        for (NSString *dir in dirs) if (!in && dir.length && same_name(@(short_path(dir.UTF8String)), @(said))) in = dir;
        if (!in && dirs.firstObject.length && is_under(short_path(dirs.firstObject.UTF8String), short_path(halt.top.UTF8String))) in = dirs.firstObject;
        // One byte is `/`, which is no disk to be told of, and would read as 1.
        return in.length < 2 ? 0 : agb_answer([in dataUsingEncoding:NSUTF8StringEncoding]);
    }
}

/// Opens the regular file at `path` for reading, on a disk that may be read, `trusted` as in `mounts_now`, and with its contents
/// there. `why` says why not. Under `OFFLINE` only.
static int open_own(NSString *path, uint64_t most, NSString *trusted, struct stat *st, int *why, NSString **where) {
    Mounts m = mounts_now(trusted);
    NSString *real = nil;
    *why = walk(path, &m, &real, st);
    if (where) *where = real;
    int fd = -1;
    if (*why == LI_FILE) {
        // Between the look and now a link may have taken the place of a folder or of the file.
        fd = open(real.UTF8String, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY);
        if (fd < 0) *why = errno == EDEADLK ? LI_AWAY : LI_OTHER;
        else if (fstat(fd, st) != 0 || !S_ISREG(st->st_mode)) *why = LI_OTHER;
        else if (!own_device(&m, st->st_dev)) *why = LI_BARRED;
        else if (st->st_flags & SF_DATALESS) *why = LI_AWAY;
        else if ((uint64_t)st->st_size > most) *why = LI_LARGE;
        if (fd >= 0 && *why != LI_FILE) { close(fd); fd = -1; }
    }
    mounts_free(&m);
    return fd;
}

static NSData *read_from(int fd, off_t start, size_t size) {
    NSMutableData *d = [NSMutableData dataWithLength:size];
    size_t have = 0;
    while (have < size) {
        ssize_t n = pread(fd, (uint8_t *)d.mutableBytes + have, size - have, start + (off_t)have);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        have += (size_t)n;
    }
    d.length = have;
    return d;
}

static BOOL good_text(const uint8_t *b, size_t n) {
    return !n || (!memchr(b, 0, n) && [[NSString alloc] initWithBytesNoCopy:(void *)b length:n encoding:NSUTF8StringEncoding freeWhenDone:NO]);
}

/// The end of a log as a page shows it, nil when that is no text. agterm's rules (`LogTail`): the line that the start cuts goes,
/// a letter that is still being written at the end does not count, nor do the zeros a log starts with after it was emptied under
/// its writer.
/// `lines` is how many of them the page shows. `clipped`: all there is to show is the end of one line.
static NSData *log_end(int fd, off_t size, uint64_t most, uint64_t lines, BOOL *clipped) {
    // One byte before them tells whether they start with a whole line.
    off_t start = MAX(0, size - (off_t)most - 1);
    BOOL cut = start > 0;
    NSData *d = read_from(fd, start, (size_t)(size - start));
    const uint8_t *b = d.bytes;
    size_t from = 0, to = d.length;
    const uint8_t *nl = cut && to ? memchr(b, '\n', to) : NULL;
    if (nl && nl + 1 < b + to) from = (size_t)(nl - b) + 1;
    else if (cut) {
        while (from < to && from < 3 && (b[from] & 0xC0) == 0x80) from++;
        *clipped = YES;
    }
    size_t zeros = from;
    while (zeros < to && !b[zeros]) zeros++;
    if (zeros < to) from = zeros;
    // Only what the page shows has to be text.
    size_t shown = to;
    for (uint64_t n = 0; shown > from; shown--) if (b[shown - 1] == '\n' && shown < to && ++n == lines) break;
    size_t end = to;
    for (int back = 1; back <= 3 && end - shown >= (size_t)back; back++) {
        uint8_t c = b[to - (size_t)back];
        if ((c & 0xC0) == 0x80) continue;
        if ((c >= 0xF0 && back < 4) || (c >= 0xE0 && c < 0xF0 && back < 3) || (c >= 0xC0 && c < 0xE0 && back < 2)) end = to - (size_t)back;
        break;
    }
    return good_text(b + shown, end - shown) ? [d subdataWithRange:NSMakeRange(from, end - from)] : nil;
}

/// Leaves what was read of a good file as the answer. `clipped` as in `log_end`.
static uint64_t read_well(NSData *d, BOOL clipped) { return LI_FILE | (clipped ? LI_CLIPPED : 0) | agb_answer(d) << 8; }

/// Checks a file before a page shows it: that it is what its name says, by its contents, and at most `most` long. Keeps what it
/// read, for `agb_take`; a picture or a PDF also for `agb_page_load`. `form` is one of `NV_FORM_*`; of a log, which may have any
/// length, the last `most` bytes are read, and the page shows `lines` lines. Returns `LI_FILE` for a good one, else why not, and
/// `LI_CLIPPED` with it for a log that `log_end` calls so. The length of what was read is in the bits from the eighth on.
uint64_t agb_path_open(const uint8_t *path, size_t path_len, uint64_t form, uint64_t most, uint64_t lines) {
    agb_answer(nil);
    @autoreleasepool {
        OFFLINE;
        struct stat st;
        int why = LI_MISSING;
        int fd = open_own(str(path, path_len), form == NV_FORM_LOG ? UINT64_MAX : most, nil, &st, &why, NULL);
        if (fd < 0) return (uint64_t)why;
        BOOL clipped = NO;
        NSData *d = form == NV_FORM_LOG ? log_end(fd, st.st_size, most, lines, &clipped) : read_from(fd, 0, (size_t)st.st_size);
        close(fd);
        if (form != NV_FORM_LOG && d.length != (size_t)st.st_size) return LI_OTHER;
        BOOL good = d != nil;
        if (form == NV_FORM_TEXT) good = good_text(d.bytes, d.length);
        if (form == NV_FORM_PICTURE) good = agb_picture_kind(d) != nil;
        if (form == NV_FORM_PDF) good = agb_is_pdf(d);
        if (!good) return LI_FALSE;
        return read_well(d, clipped);
    }
}

/// Where `folder` really is, if its disk may be read: whoever named it, or a file in it, without a click chose it. Else nil.
static NSString *trusted_folder(NSString *folder, uint64_t clicked) {
    char at[PATH_MAX];
    return !clicked && realpath(folder.fileSystemRepresentation, at) ? str((const uint8_t *)at, strlen(at)) : nil;
}

uint64_t agb_path_real(const uint8_t *path, size_t path_len, uint64_t clicked) {
    agb_answer(nil);
    @autoreleasepool {
        OFFLINE;
        struct stat st;
        NSString *real = nil, *named = str(path, path_len);
        Mounts m = mounts_now(trusted_folder(named.stringByDeletingLastPathComponent, clicked));
        BOOL is = walk(named, &m, &real, &st) == LI_FILE && lstat(named.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode);
        mounts_free(&m);
        return agb_answer(is ? [real dataUsingEncoding:NSUTF8StringEncoding] : nil);
    }
}

/// Reads the markdown file at `path`, to which one opened from `origin` has a link. It must be in the folder of that file or
/// below it, both looked up to where they really are, and not in one that is / or the home folder. Whoever wrote the
/// page chose the path, so it is looked up as a clicked one is. `clicked`: a program in a terminal chose the folder too.
/// Answers as `agb_path_open` does.
uint64_t agb_path_beside(const uint8_t *origin, size_t origin_len, const uint8_t *path, size_t path_len, uint64_t clicked, uint64_t most) {
    agb_answer(nil);
    @autoreleasepool {
        OFFLINE;
        struct stat st;
        NSString *first = str(origin, origin_len), *from = nil, *real = nil;
        NSString *trusted = trusted_folder(first.stringByDeletingLastPathComponent, clicked);
        Mounts m = mounts_now(trusted);
        int why = walk(first, &m, &from, &st);
        mounts_free(&m);
        if (why != LI_FILE) return (uint64_t)why;
        NSString *root = from.stringByDeletingLastPathComponent;
        // By what they are, as one folder can have two paths.
        struct stat in, whole;
        if (stat(root.fileSystemRepresentation, &in) != 0) return LI_MISSING;
        for (NSString *wide in @[ @"/", NSHomeDirectory() ])
            if (stat(wide.fileSystemRepresentation, &whole) == 0 && whole.st_dev == in.st_dev && whole.st_ino == in.st_ino) return LI_OUTSIDE;
        int fd = open_own(str(path, path_len), most, trusted, &st, &why, &real);
        // Where a file is that was not opened is nobody's business.
        if (real && !([real hasPrefix:[root stringByAppendingString:@"/"]] && [@[ @"md", @"markdown" ] containsObject:real.pathExtension.lowercaseString])) {
            if (fd >= 0) close(fd);
            return LI_OUTSIDE;
        }
        if (fd < 0) return (uint64_t)why;
        NSData *d = read_from(fd, 0, (size_t)st.st_size);
        close(fd);
        if (d.length != (size_t)st.st_size) return LI_OTHER;
        if (!good_text(d.bytes, d.length)) return LI_FALSE;
        return read_well(d, NO);
    }
}

static uint64_t mark_of(const struct stat *st) {
    uint64_t t = (uint64_t)st->st_mtimespec.tv_sec * 1000000000ull + (uint64_t)st->st_mtimespec.tv_nsec;
    return ((t * 31 + (uint64_t)st->st_size) * 31 + st->st_ino) | 1;
}

uint64_t agb_path_mark(const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        OFFLINE;
        struct stat st;
        int why = LI_MISSING;
        int fd = open_own(str(path, path_len), UINT64_MAX, nil, &st, &why, NULL);
        if (fd < 0) return 0;
        close(fd);
        return mark_of(&st);
    }
}

/// Changes whenever the file does; 0 while there is no such file.
uint64_t agb_file_mark(const uint8_t *path, size_t path_len) {
    AGB_POOL;
    struct stat st;
    if (stat(str(path, path_len).fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return 0;
    return mark_of(&st);
}

/// `agb_unmarked_test`. Tests run on several threads.
static _Thread_local BOOL t_unmarked;

/// Has this thread fail to mark any file. Tests only: no file was found that refuses the mark.
void agb_unmarked_test(uint64_t on) { t_unmarked = on != 0; }

/// Marks a copy from another Mac as a browser marks what it downloads.
static BOOL mark_download(NSURL *file) {
    NSDictionary *from = @{ (id)kLSQuarantineAgentNameKey : @"AgtermBlood", (id)kLSQuarantineTypeKey : (id)kLSQuarantineTypeOtherDownload };
    return !t_unmarked && [file setResourceValue:from forKey:NSURLQuarantinePropertiesKey error:nil];
}

uint64_t agb_file_quarantine(const uint8_t *path, size_t path_len) {
    AGB_POOL;
    return mark_download([NSURL fileURLWithPath:str(path, path_len) isDirectory:NO]);
}

static uint64_t save_failed(int why) { return why == ENOSPC || why == EDQUOT ? NV_SAVE_FULL : why == EEXIST ? NV_SAVE_TAKEN : NV_SAVE_UNWRITTEN; }

/// The bytes of the regular file `from` in the new file `to`.
static uint64_t save_bytes(const char *from, const char *to) {
    struct stat st;
    int in = open(from, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (in < 0) return NV_SAVE_UNWRITTEN;
    int out = -1;
    uint64_t said = NV_SAVE_UNWRITTEN;
    if (fstat(in, &st) == 0 && S_ISREG(st.st_mode)) {
        out = open(to, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0666);
        if (out < 0) said = save_failed(errno);
    }
    if (out >= 0) {
        said = fcopyfile(in, out, NULL, COPYFILE_DATA) == 0 ? NV_SAVE_DONE : save_failed(errno);
        // A disk of another machine may say only now that it has no room.
        if (close(out) != 0 && said == NV_SAVE_DONE) said = save_failed(errno);
    }
    close(in);
    return said;
}

/// Puts the finished file at its place. Without `replaces` nothing was there when the user chose that, so nothing gives way.
static uint64_t save_place(const char *made, const char *to, BOOL replaces) {
    if (!replaces) {
        if (renamex_np(made, to, RENAME_EXCL) == 0) return NV_SAVE_DONE;
        if (errno != ENOTSUP && errno != EINVAL) return save_failed(errno);
        // A disk that cannot do both in one step.
        struct stat st;
        if (lstat(to, &st) == 0) return NV_SAVE_TAKEN;
    }
    return rename(made, to) == 0 ? NV_SAVE_DONE : save_failed(errno);
}

/// Copies the file at `from` to `to`, which the user chose, and marks it as downloaded. It is made whole in a folder that macOS
/// keeps for that on the same disk, so a failure leaves what is at `to` as it is, and a link there is replaced and not
/// followed. One of `NV_SAVE_*`. Runs on any thread.
uint64_t agb_file_save(const uint8_t *from, size_t from_len, const uint8_t *to, size_t to_len, uint64_t replaces) {
    AGB_POOL;
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *place = [NSURL fileURLWithPath:str(to, to_len) isDirectory:NO];
    NSError *no = nil;
    NSURL *room = [files URLForDirectory:NSItemReplacementDirectory inDomain:NSUserDomainMask appropriateForURL:place create:YES error:&no];
    if (!room) return no.code == NSFileWriteOutOfSpaceError ? NV_SAVE_FULL : NV_SAVE_UNWRITTEN;
    NSURL *made = [room URLByAppendingPathComponent:@"file" isDirectory:NO];
    uint64_t said = save_bytes(str(from, from_len).fileSystemRepresentation, made.fileSystemRepresentation);
    if (said == NV_SAVE_DONE && !mark_download(made)) said = NV_SAVE_UNMARKED;
    if (said == NV_SAVE_DONE) said = save_place(made.fileSystemRepresentation, place.fileSystemRepresentation, replaces != 0);
    [files removeItemAtURL:room error:nil];
    return said;
}

/// The end of a log that a script named, of which the page shows `lines` lines. Answers as `agb_path_open` does.
uint64_t agb_file_tail(const uint8_t *path, size_t path_len, uint64_t most, uint64_t lines) {
    agb_answer(nil);
    @autoreleasepool {
        struct stat st;
        // One that is no file can keep the reader waiting.
        int fd = open(str(path, path_len).fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) return LI_MISSING;
        BOOL file = fstat(fd, &st) == 0 && S_ISREG(st.st_mode), clipped = NO;
        NSData *d = file ? log_end(fd, st.st_size, most, lines, &clipped) : nil;
        close(fd);
        if (!d) return file ? LI_FALSE : LI_OTHER;
        return read_well(d, clipped);
    }
}

/// A picture inside `folder` and which of `VW_KINDS` it is. Whoever wrote the page chose `path`, so it is looked up as a clicked
/// one is. `clicked`: a program in a terminal chose the folder too.
uint64_t agb_picture(const uint8_t *folder, size_t folder_len, const uint8_t *path, size_t path_len, uint64_t clicked, uint64_t most) {
    agb_answer(nil);
    @autoreleasepool {
        NSString *from = str(folder, folder_len), *dir = nil, *file = nil;
        NSString *want = [NSString stringWithFormat:@"%@/%@", from, str(path, path_len)];
        struct stat st;
        OFFLINE;
        NSString *trusted = trusted_folder(from, clicked);
        Mounts m = mounts_now(trusted);
        BOOL inside = walk(from, &m, &dir, &st) == LI_FOLDER && walk(want, &m, &file, &st) == LI_FILE &&
            [file hasPrefix:[dir isEqualToString:@"/"] ? dir : [dir stringByAppendingString:@"/"]];
        mounts_free(&m);
        if (!inside || ![@[ @"png", @"jpg", @"jpeg", @"gif", @"webp" ] containsObject:file.pathExtension.lowercaseString]) return 0;
        int why = LI_MISSING;
        int fd = open_own(file, most, trusted, &st, &why, NULL);
        if (fd < 0) return 0;
        NSData *d = read_from(fd, 0, (size_t)st.st_size);
        close(fd);
        NSUInteger kind = [@[ @"png", @"jpeg", @"gif", @"webp" ] indexOfObject:agb_picture_kind(d) ?: @""];
        return kind == NSNotFound ? 0 : agb_answer(d) << 8 | (uint64_t)(kind + 1);
    }
}

uint64_t agb_picture_size(const uint8_t *path, size_t path_len, uint64_t read) {
    @autoreleasepool {
        CGImageSourceRef from = NULL;
        // Only what pages show gets to the decoder, whatever the name says.
        if (read) {
            NSData *left = agb_left_answer();
            if (left && agb_picture_kind(left)) from = CGImageSourceCreateWithData((__bridge CFDataRef)left, NULL);
        } else {
            OFFLINE;
            NSString *file = str(path, path_len);
            int fd = open(file.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
            if (fd < 0) return 0;
            NSData *head = read_from(fd, 0, 12);
            close(fd);
            if (agb_picture_kind(head)) from = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file], NULL);
        }
        if (!from) return 0;
        NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(from, 0, NULL));
        CFRelease(from);
        uint64_t w = [props[(id)kCGImagePropertyPixelWidth] unsignedIntValue], h = [props[(id)kCGImagePropertyPixelHeight] unsignedIntValue];
        int turned = [props[(id)kCGImagePropertyOrientation] intValue];
        return turned >= 5 && turned <= 8 ? h << 32 | w : w << 32 | h;
    }
}
