#include "dualis_archive.h"
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#ifdef _WIN32
#include <io.h>
#include <sys/stat.h>
#include <time.h>
#include <wchar.h>
#include <windows.h>
typedef long long ssize_t;
typedef unsigned short mode_t;
#define strdup _strdup
#else
#include <unistd.h>
#endif

// macOS ships libarchive but not its headers; these are the few stable entry points Dualis uses.
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_filter_all(struct archive *);
int archive_read_support_format_all(struct archive *);
int archive_read_open_filename(struct archive *, const char *, size_t);
#ifdef _WIN32
int archive_read_open_filename_w(struct archive *, const wchar_t *, size_t);

// A path as the core writes it ("/C:/x/a.zip", "/\\server/share/a.zip") or as Windows does, in UTF-8, becomes the
// wide form the system calls take; the narrow calls would read it in the ANSI code page and lose characters.
static wchar_t *wide_path(const char *path) {
    if (path[0] == '/' && ((path[1] && path[2] == ':') || path[1] == '\\')) path++;
    int n = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    if (n <= 0) return NULL;
    wchar_t *w = malloc((size_t)n * sizeof(wchar_t));
    if (!w) return NULL;
    MultiByteToWideChar(CP_UTF8, 0, path, -1, w, n);
    for (wchar_t *c = w; *c; c++) if (*c == L'/') *c = L'\\';
    return w;
}
#endif
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
int archive_read_has_encrypted_entries(struct archive *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
const char *archive_entry_pathname(struct archive_entry *);
#ifdef _WIN32
const wchar_t *archive_entry_pathname_w(struct archive_entry *);
int archive_read_set_format_option(struct archive *, const char *, const char *, const char *);
#endif
int64_t archive_entry_size(struct archive_entry *);
time_t archive_entry_mtime(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
mode_t archive_entry_perm(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);

#define ARC_OK 0
#define ARC_WARN (-20)

static struct archive *open_archive(const char *path) {
    struct archive *a = archive_read_new();
    if (!a) return NULL;
    archive_read_support_filter_all(a);
    archive_read_support_format_all(a);
#ifdef _WIN32
    // Zip names without the UTF-8 mark are in the PC's OEM code page (what Windows tools write). The library would
    // otherwise pass their bytes through unchanged, and every umlaut would come out as a control character.
    char charset[16];
    snprintf(charset, sizeof(charset), "CP%u", GetOEMCP());
    archive_read_set_format_option(a, "zip", "hdrcharset", charset);
    wchar_t *w = wide_path(path);
    int opened = w ? archive_read_open_filename_w(a, w, 1 << 16) : -1;
    free(w);
#else
    int opened = archive_read_open_filename(a, path, 1 << 16);
#endif
    if (opened != ARC_OK) {
        archive_read_free(a);
        return NULL;
    }
    return a;
}

int dualis_arc_list(const char *archive, dualis_arc_entry **entries, size_t *count, int *encrypted) {
    struct archive *a = open_archive(archive);
    if (!a) return -1;
    dualis_arc_entry *list = NULL;
    size_t n = 0, cap = 0;
    long ordinal = 0;
    struct archive_entry *e;
    int r;
    *encrypted = 0;
    while ((r = archive_read_next_header(a, &e)) == ARC_OK || r == ARC_WARN) {
        const char *name = archive_entry_pathname_utf8(e);
#ifdef _WIN32
        // Without a C locale set the UTF-8 form is missing for names outside ASCII; the wide form is always there.
        char converted[4096];
        const wchar_t *wide = name ? NULL : archive_entry_pathname_w(e);
        if (wide && WideCharToMultiByte(CP_UTF8, 0, wide, -1, converted, sizeof(converted), NULL, NULL) > 0) name = converted;
#endif
        if (!name) name = archive_entry_pathname(e);
        if (archive_entry_is_encrypted(e) > 0) *encrypted = 1;
        if (name) {
            if (n == cap) {
                cap = cap ? cap * 2 : 256;
                dualis_arc_entry *grown = realloc(list, cap * sizeof(*list));
                if (!grown) break;
                list = grown;
            }
            mode_t type = archive_entry_filetype(e);
            list[n].path = strdup(name);
            list[n].size = archive_entry_size(e);
            list[n].mtime = (long long)archive_entry_mtime(e);
            list[n].kind = type == 0040000 ? 1 : type == 0100000 ? 0 : type == 0120000 ? 2 : 3;
            list[n].mode = archive_entry_perm(e);
            list[n].ordinal = ordinal;
            n++;
        }
        ordinal++;
    }
    if (archive_read_has_encrypted_entries(a) > 0) *encrypted = 1;
    archive_read_free(a);
    *entries = list;
    *count = n;
    return 0;
}

void dualis_arc_free(dualis_arc_entry *entries, size_t count) {
    for (size_t i = 0; i < count; i++) free(entries[i].path);
    free(entries);
}

static int write_current(struct archive *a, const char *dest) {
#ifdef _WIN32
    // _O_EXCL: the target must be a new file of ours; the call fails if anything, a link included, has that name.
    wchar_t *w = wide_path(dest);
    if (!w) return -1;
    int fd = _wopen(w, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY, _S_IREAD | _S_IWRITE);
    if (fd < 0) { free(w); return -1; }
#else
    // O_EXCL and O_NOFOLLOW: the target must be a new file of ours, never something planted in the temp folder.
    int fd = open(dest, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return -1;
#endif
    static const size_t block = 1 << 17;
    char *buf = malloc(block);
    ssize_t got = -1;
    int ok = buf != NULL;
#ifdef _WIN32
    while (ok && (got = archive_read_data(a, buf, block)) > 0) {
        if (_write(fd, buf, (unsigned)got) != got) ok = 0;
    }
    if (got < 0) ok = 0;
    free(buf);
    _close(fd);
    if (!ok) _wunlink(w);
    free(w);
#else
    while (ok && (got = archive_read_data(a, buf, block)) > 0) {
        if (write(fd, buf, (size_t)got) != got) ok = 0;
    }
    if (got < 0) ok = 0;
    free(buf);
    close(fd);
    if (!ok) unlink(dest);
#endif
    return ok ? 0 : -1;
}

int dualis_arc_extract(const char *archive, long wanted, const char *dest) {
    struct archive *a = open_archive(archive);
    if (!a) return -1;
    struct archive_entry *e;
    long ordinal = 0;
    int r, result = wanted < 0 ? 0 : -1;
    while ((r = archive_read_next_header(a, &e)) == ARC_OK || r == ARC_WARN) {
        if (archive_entry_filetype(e) == 0100000) {
            if (wanted < 0) {
                char path[2048];
                snprintf(path, sizeof(path), "%s/%ld", dest, ordinal);
                if (write_current(a, path) != 0) result = -1;
            } else if (ordinal == wanted) {
                result = write_current(a, dest);
                break;
            }
        }
        ordinal++;
    }
    archive_read_free(a);
    return result;
}
