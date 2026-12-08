#ifndef DUALIS_ARCHIVE_H
#define DUALIS_ARCHIVE_H
#include <stddef.h>

typedef struct {
    char *path;          // UTF-8, as stored in the archive
    long long size;
    long long mtime;
    int kind;            // 0 file, 1 folder, 2 link, 3 other
    unsigned mode;
    long ordinal;        // position in the archive, the handle for extraction
} dualis_arc_entry;

// 0 on success. `encrypted` is set when at least one entry needs a password.
int dualis_arc_list(const char *archive, dualis_arc_entry **entries, size_t *count, int *encrypted);
void dualis_arc_free(dualis_arc_entry *entries, size_t count);

// Writes the regular file at `ordinal` to dest_file; with ordinal < 0 writes every regular file to dest_dir/<ordinal>.
// Names inside the archive are never used as output paths.
int dualis_arc_extract(const char *archive, long ordinal, const char *dest);
#endif
