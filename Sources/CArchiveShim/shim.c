#include "dualis_archive.h"
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

// macOS ships libarchive but not its headers; these are the few stable entry points Dualis uses.
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_filter_all(struct archive *);
int archive_read_support_format_all(struct archive *);
int archive_read_open_filename(struct archive *, const char *, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
int archive_read_has_encrypted_entries(struct archive *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
const char *archive_entry_pathname(struct archive_entry *);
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
    if (archive_read_open_filename(a, path, 1 << 16) != ARC_OK) {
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
    // O_EXCL and O_NOFOLLOW: the target must be a new file of ours, never something planted in the temp folder.
    int fd = open(dest, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return -1;
    static const size_t block = 1 << 17;
    char *buf = malloc(block);
    ssize_t got = -1;
    int ok = buf != NULL;
    while (ok && (got = archive_read_data(a, buf, block)) > 0) {
        if (write(fd, buf, (size_t)got) != got) ok = 0;
    }
    if (got < 0) ok = 0;
    free(buf);
    close(fd);
    if (!ok) unlink(dest);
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
