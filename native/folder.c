// What a Files page reads from disk: the names in a folder, and files under the folder that the page was opened for. Nothing
// here leads out of that folder, whatever links are in it, and nothing goes into git's own folder. These calls run on the
// thread of `src/folder_hub.blood`: they keep nothing between two calls and touch nothing of AppKit. On every Unix alike, so
// that the tests on Linux run the code of the Mac.

#include "agb.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

// A folder on the way to a file has to be passed, not listed.
#if defined O_PATH
#define PASS (O_PATH | O_DIRECTORY)
#elif defined O_SEARCH
#define PASS (O_SEARCH | O_DIRECTORY)
#else
#define PASS (O_RDONLY | O_DIRECTORY)
#endif

enum { MOST_LINKS = 32 };

/// The text of a path with a zero at its end. False for one that no path can be.
static bool text_of(const uint8_t *from, size_t len, char *out) {
    if (len >= PATH_MAX || (len && memchr(from, 0, len))) return false;
    if (len) memcpy(out, from, len);
    out[len] = 0;
    return true;
}

/// Whether `path` is `top` or in it. Both without a slash at the end.
static bool within(const char *path, const char *top) {
    size_t n = strlen(top);
    return !strncmp(path, top, n) && (!path[n] || path[n] == '/');
}

static bool is_git(const char *name) { return !strcasecmp(name, ".git"); }

/// Whether `rel` is a path as a listing has them: names alone, none of them git's folder. "" is the folder itself.
static bool plain(const char *rel) {
    if (!*rel) return true;
    for (const char *p = rel;; p++) {
        size_t n = strcspn(p, "/");
        char name[NAME_MAX + 1];
        if (!n || n > NAME_MAX) return false;
        memcpy(name, p, n);
        name[n] = 0;
        if (!strcmp(name, ".") || !strcmp(name, "..") || is_git(name)) return false;
        p += n;
        if (!*p) return true;
    }
}

/// The folder `root` in `real`, when it is where its path says: one that a link has taken the place of since the page opened, or
/// one above it, is another folder. / is none: everything is in it.
static bool real_root(const uint8_t *root, size_t len, char *real) {
    char given[PATH_MAX];
    return len > 1 && text_of(root, len, given) && given[0] == '/' && realpath(given, real) && !strcmp(given, real);
}

/// Where `rel` in the folder leads, as a path from the folder with no link left in it. Links are followed by hand, and one that
/// leads out of the folder is not even looked at: a disk of another machine could be there. Without `last` the last name is
/// taken as it is, a link too. The folder can have been opened by a path with a link in it: `named` is that path, and only tells
/// that a link written so goes on in the folder. Nothing looks at it or opens it.
static int lead(const char *real, const uint8_t *named, size_t named_len, const char *rel, bool last, char *out) {
    char at[PATH_MAX], rest[2 * PATH_MAX], next[2 * PATH_MAX], link[PATH_MAX], also[PATH_MAX];
    const size_t top = strlen(real);
    while (named_len > 1 && named[named_len - 1] == '/') named_len--;
    // / is no name for the folder, and "" would be one for everything.
    if (named_len < 2 || *named != '/' || !text_of(named, named_len, also)) *also = 0;
    int links = 0;
    if (!plain(rel)) return NV_IN_OUTSIDE;
    strcpy(at, real);
    strcpy(rest, rel);
    while (*rest) {
        char name[NAME_MAX + 1];
        size_t n = strcspn(rest, "/");
        if (n > NAME_MAX) return NV_IN_NOTHING;
        memcpy(name, rest, n);
        name[n] = 0;
        n += rest[n] == '/';
        memmove(rest, rest + n, strlen(rest + n) + 1);
        if (!*name || !strcmp(name, ".")) continue;
        if (!strcmp(name, "..")) {
            // Every folder in `at` is a real one, so its text tells where it is.
            char *slash = strrchr(at, '/');
            if (slash) *slash = 0;
            continue;
        }
        size_t size = strlen(at);
        if (size + strlen(name) + 1 >= PATH_MAX) return NV_IN_NOTHING;
        memcpy(next, at, size);
        next[size] = '/';
        strcpy(next + size + 1, name);
        if (!within(next, real)) {
            // On the way back into the folder only.
            if (!within(real, next)) return NV_IN_OUTSIDE;
            strcpy(at, next);
            continue;
        }
        if (strlen(next) > top) {
            if (is_git(name)) return NV_IN_OUTSIDE;
            struct stat st;
            if (*rest || last) {
                if (lstat(next, &st) != 0) return NV_IN_NOTHING;
                if (S_ISLNK(st.st_mode)) {
                    ssize_t got = readlink(next, link, sizeof link - 1);
                    if (got <= 0 || ++links > MOST_LINKS) return NV_IN_NOTHING;
                    link[got] = 0;
                    const char *to = link;
                    if (*link == '/') {
                        size_t own = within(link, real) ? top : *also && within(link, also) ? strlen(also) : 0;
                        strcpy(at, own ? real : "");
                        to = link + own;
                    }
                    size_t a = strlen(to), b = strlen(rest);
                    if (a + b + 2 > sizeof rest) return NV_IN_NOTHING;
                    memmove(rest + a + 1, rest, b + 1);
                    memcpy(rest, to, a);
                    rest[a] = '/';
                    continue;
                }
                if (*rest && !S_ISDIR(st.st_mode)) return NV_IN_NOTHING;
            }
        }
        strcpy(at, next);
    }
    if (!within(at, real)) return NV_IN_OUTSIDE;
    strcpy(out, strlen(at) > top ? at + top + 1 : "");
    return NV_IN_FILE;
}

/// Opens what is at `rel`, one name at a time and through no link: one that has come since `lead` looked opens nothing.
static int open_in(const char *real, const char *rel, int how) {
    int dir = open(real, (*rel ? PASS : how) | O_NOFOLLOW | O_CLOEXEC);
    while (dir >= 0 && *rel) {
        char name[NAME_MAX + 1];
        size_t n = strcspn(rel, "/");
        if (n > NAME_MAX) { close(dir); return -1; }
        memcpy(name, rel, n);
        name[n] = 0;
        rel += n + (rel[n] == '/');
        // A pipe would wait for its writer.
        int next = openat(dir, name, (*rel ? PASS : how) | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        close(dir);
        dir = next;
    }
    return dir;
}

/// Changes whenever the file does; never 0.
static uint64_t mark_of(const struct stat *st) {
#ifdef __APPLE__
    const struct timespec *t = &st->st_mtimespec;
#else
    const struct timespec *t = &st->st_mtim;
#endif
    uint64_t ns = (uint64_t)t->tv_sec * 1000000000ull + (uint64_t)t->tv_nsec;
    return ((((ns * 31 + (uint64_t)st->st_size) * 31 + (uint64_t)st->st_ino) * 31 + (uint64_t)st->st_dev) * 31 + (uint64_t)st->st_mode) << 1 | 1;
}

/// Where a path really is, in `out`, and what: `NV_IN_FOLDER`, `NV_IN_UNREAD` for a folder that may not be read, `NV_IN_FILE`
/// for anything else and `NV_IN_NOTHING`. `size` is the length.
uint64_t agb_in_real(const uint8_t *path, size_t path_len, uint8_t *out, size_t cap, uint64_t *size) {
    char given[PATH_MAX], real[PATH_MAX];
    struct stat st;
    *size = 0;
    if (!path_len || !text_of(path, path_len, given) || !realpath(given, real) || stat(real, &st) != 0) return NV_IN_NOTHING;
    size_t n = strlen(real);
    if (n > cap) return NV_IN_NOTHING;
    memcpy(out, real, n);
    *size = n;
    if (!S_ISDIR(st.st_mode)) return NV_IN_FILE;
    return access(real, R_OK | X_OK) == 0 ? NV_IN_FOLDER : NV_IN_UNREAD;
}

/// What is at `rel` in the folder `root`, a link as such. With `follow` 1 what the link leads to, and `mark` for a file.
uint64_t agb_in_look(const uint8_t *root, size_t root_len, const uint8_t *named, size_t named_len, const uint8_t *rel, size_t rel_len, uint64_t follow, uint64_t *mark) {
    char real[PATH_MAX], path[PATH_MAX], at[PATH_MAX];
    struct stat st;
    *mark = 0;
    if (!real_root(root, root_len, real) || !text_of(rel, rel_len, path)) return NV_IN_NOTHING;
    int why = lead(real, named, named_len, path, follow != 0, at);
    if (why != NV_IN_FILE) return (uint64_t)why;
    if (strlen(real) + strlen(at) + 1 >= PATH_MAX) return NV_IN_NOTHING;
    size_t n = strlen(real);
    if (*at) { real[n] = '/'; strcpy(real + n + 1, at); }
    if (lstat(real, &st) != 0) return NV_IN_NOTHING;
    if (S_ISDIR(st.st_mode)) return NV_IN_FOLDER;
    if (S_ISLNK(st.st_mode)) return NV_IN_LINK;
    if (!S_ISREG(st.st_mode)) return NV_IN_OTHER;
    *mark = mark_of(&st);
    return NV_IN_FILE;
}

/// What the link at `rel` in the folder `root` says, in `out`, and nothing looks at where that leads. `NV_IN_LINK` when it was
/// read; `size` is its length.
uint64_t agb_in_link(const uint8_t *root, size_t root_len, const uint8_t *named, size_t named_len, const uint8_t *rel, size_t rel_len, uint8_t *out, size_t cap,
                     uint64_t *size) {
    char real[PATH_MAX], path[PATH_MAX], at[PATH_MAX];
    *size = 0;
    if (!real_root(root, root_len, real) || !text_of(rel, rel_len, path)) return NV_IN_NOTHING;
    int why = lead(real, named, named_len, path, false, at);
    if (why != NV_IN_FILE) return (uint64_t)why;
    char *slash = strrchr(at, '/');
    if (slash) *slash = 0;
    int dir = open_in(real, slash ? at : "", PASS);
    if (dir < 0) return NV_IN_NOTHING;
    ssize_t got = readlinkat(dir, slash ? slash + 1 : at, (char *)out, cap);
    close(dir);
    if (got <= 0) return NV_IN_NOTHING;
    *size = (uint64_t)got;
    return NV_IN_LINK;
}

/// Reads the file at `rel` in the folder `root` into `out`: `NV_IN_FILE` when all of it is there. `size` is its length and
/// `mark` as in `agb_in_look`. `NV_IN_ROOM` when `out` is too short for it, and `NV_IN_LARGE` when it is longer than `most`.
uint64_t agb_in_read(const uint8_t *root, size_t root_len, const uint8_t *named, size_t named_len, const uint8_t *rel, size_t rel_len, uint64_t most,
                     uint8_t *out, size_t cap, uint64_t *size, uint64_t *mark) {
    char real[PATH_MAX], path[PATH_MAX], at[PATH_MAX];
    struct stat st;
    *size = *mark = 0;
    if (!real_root(root, root_len, real) || !text_of(rel, rel_len, path)) return NV_IN_NOTHING;
    int why = lead(real, named, named_len, path, true, at);
    if (why != NV_IN_FILE) return (uint64_t)why;
    int fd = open_in(real, at, O_RDONLY);
    if (fd < 0) return errno == ENOENT ? NV_IN_NOTHING : NV_IN_UNREAD;
    uint64_t code = NV_IN_UNREAD;
    if (fstat(fd, &st) != 0) *size = 0;
    else if (S_ISREG(st.st_mode)) {
        *size = (uint64_t)st.st_size;
        *mark = mark_of(&st);
        code = NV_IN_FILE;
        size_t got = 0;
        if (*size > most) code = NV_IN_LARGE;
        // One byte more shows that nothing came after the size was asked.
        else if (*size + 1 > cap) code = NV_IN_ROOM;
        else while (got < cap) {
            ssize_t n = read(fd, out + got, cap - got);
            if (n < 0 && errno == EINTR) continue;
            if (n < 0) code = NV_IN_UNREAD;
            if (n <= 0) break;
            got += (size_t)n;
        }
        if (code == NV_IN_FILE) {
            if (got == cap) code = got > most ? NV_IN_LARGE : NV_IN_ROOM;
            *size = got;
        }
    } else code = S_ISDIR(st.st_mode) ? NV_IN_FOLDER : NV_IN_OTHER;
    close(fd);
    return code;
}

/// Reads the file at `rel` in the folder `root` from the byte `from` on, as much as `out` takes: `got` bytes, none at its end.
/// `size` and `mark` are of the whole file, and this mark changes also when only the file's times were put back; an `out` of no length asks for these alone. `rel` is no link and
/// leads through none. What a system would first fetch from a server is `NV_IN_UNREAD`.
uint64_t agb_in_part(const uint8_t *root, size_t root_len, const uint8_t *rel, size_t rel_len, uint64_t from, uint8_t *out, size_t cap, uint64_t *got,
                     uint64_t *size, uint64_t *mark) {
    char real[PATH_MAX], path[PATH_MAX];
    struct stat st;
    *got = *size = *mark = 0;
    if (from > INT64_MAX || !real_root(root, root_len, real) || !text_of(rel, rel_len, path) || !plain(path)) return NV_IN_NOTHING;
    int fd = open_in(real, path, O_RDONLY);
    if (fd < 0) return errno == ENOENT ? NV_IN_NOTHING : NV_IN_UNREAD;
    uint64_t code = NV_IN_UNREAD;
    if (fstat(fd, &st) == 0) {
        code = S_ISREG(st.st_mode) ? NV_IN_FILE : S_ISDIR(st.st_mode) ? NV_IN_FOLDER : NV_IN_OTHER;
#ifdef SF_DATALESS
        if (cap && st.st_flags & SF_DATALESS) code = NV_IN_UNREAD;
#endif
    }
    if (code == NV_IN_FILE) {
        *size = (uint64_t)st.st_size;
#ifdef __APPLE__
        const struct timespec *t = &st.st_ctimespec;
#else
        const struct timespec *t = &st.st_ctim;
#endif
        *mark = (mark_of(&st) * 31 + (uint64_t)t->tv_sec * 1000000000ull + (uint64_t)t->tv_nsec) << 1 | 1;
        while (*got < cap) {
            ssize_t n = pread(fd, out + *got, cap - *got, (off_t)(from + *got));
            if (n < 0 && errno == EINTR) continue;
            if (n < 0) code = NV_IN_UNREAD;
            if (n <= 0) break;
            *got += (uint64_t)n;
        }
    }
    close(fd);
    return code;
}

static char kind_of(int dir, const struct dirent *e) {
    struct stat st;
    if (e->d_type == DT_DIR) return 'd';
    if (e->d_type != DT_UNKNOWN) return 'f';
    return fstatat(dir, e->d_name, &st, AT_SYMLINK_NOFOLLOW) == 0 && S_ISDIR(st.st_mode) ? 'd' : 'f';
}

/// The names in the folder `rel` of `root`, "" for that itself, but for git's own: each as `d` for a folder or `f`, the name
/// and a zero. A link is an `f`, wherever it leads, and `rel` leads through none. `size` is how many bytes there are; only what
/// fits is in `out`. After `most` names it stops, and `cut` is 1. `NV_IN_FOLDER` when it was read.
uint64_t agb_in_list(const uint8_t *root, size_t root_len, const uint8_t *rel, size_t rel_len, uint64_t most,
                     uint8_t *out, size_t cap, uint64_t *size, uint64_t *cut) {
    char real[PATH_MAX], path[PATH_MAX];
    *size = *cut = 0;
    if (!real_root(root, root_len, real) || !text_of(rel, rel_len, path) || !plain(path)) return NV_IN_NOTHING;
    int fd = open_in(real, path, O_RDONLY | O_DIRECTORY);
    DIR *dir = fd < 0 ? NULL : fdopendir(fd);
    if (!dir) {
        if (fd >= 0) close(fd);
        return NV_IN_UNREAD;
    }
    uint64_t count = 0;
    for (;;) {
        errno = 0;
        const struct dirent *e = readdir(dir);
        if (!e) break;
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..") || is_git(e->d_name)) continue;
        if (count++ >= most) { *cut = 1; break; }
        size_t n = strlen(e->d_name) + 1;
        if (*size + n + 1 <= cap) {
            out[*size] = (uint8_t)kind_of(fd, e);
            memcpy(out + *size + 1, e->d_name, n);
        }
        *size += n + 1;
    }
    bool good = errno == 0 || *cut;
    closedir(dir);
    return good ? NV_IN_FOLDER : NV_IN_UNREAD;
}

/// Ends the app at once, without waiting for a thread that hangs in a read of a dead disk.
void agb_leave(uint64_t code) { _exit((int)code); }
