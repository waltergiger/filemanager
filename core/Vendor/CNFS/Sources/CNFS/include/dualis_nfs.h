#ifndef DUALIS_NFS_H
#define DUALIS_NFS_H

#include <stddef.h>
#include <stdint.h>

/* A flat interface over libnfs so the Swift side needs none of its structures.
   Every call blocks for at most the timeout given at open and returns 0 or a positive count on success,
   a negative errno on failure. One handle must be used from one thread at a time. */

/* A Windows library offers only what is marked for export. */
#ifdef _WIN32
#define DUALIS_NFS_API __declspec(dllexport)
#else
#define DUALIS_NFS_API
#endif

typedef struct dualis_nfs dualis_nfs;

struct dualis_nfs_options {
    const char *server;
    const char *export_path;
    int version;      /* 3 or 4 */
    int nfs_port;     /* 0: ask the server's portmapper (v3) or use 2049 (v4) */
    int mount_port;   /* 0: ask the portmapper; only used by v3 */
    int uid;          /* -1: the user this process runs as */
    int gid;
    int timeout_ms;
};

struct dualis_nfs_stat {
    int kind;         /* 0 file, 1 directory, 2 other */
    int is_link;
    uint32_t mode;
    uint64_t size;
    double modified;  /* seconds since 1970 */
};

typedef void (*dualis_nfs_entry)(void *context, const char *name, const struct dualis_nfs_stat *st);

DUALIS_NFS_API int dualis_nfs_open(const struct dualis_nfs_options *options, dualis_nfs **out, char *error, size_t error_size);
DUALIS_NFS_API void dualis_nfs_close(dualis_nfs *h);
DUALIS_NFS_API void dualis_nfs_set_timeout(dualis_nfs *h, int timeout_ms);
DUALIS_NFS_API const char *dualis_nfs_error(dualis_nfs *h);

DUALIS_NFS_API int dualis_nfs_list(dualis_nfs *h, const char *path, dualis_nfs_entry each, void *context);
DUALIS_NFS_API int dualis_nfs_stat_path(dualis_nfs *h, const char *path, struct dualis_nfs_stat *st);
DUALIS_NFS_API int dualis_nfs_read(dualis_nfs *h, const char *path, uint64_t offset, void *buffer, size_t length);
/* offset 0 creates the file or starts it over. */
DUALIS_NFS_API int dualis_nfs_write(dualis_nfs *h, const char *path, uint64_t offset, const void *buffer, size_t length);
DUALIS_NFS_API int dualis_nfs_mkdir(dualis_nfs *h, const char *path);
DUALIS_NFS_API int dualis_nfs_rmdir(dualis_nfs *h, const char *path);
DUALIS_NFS_API int dualis_nfs_unlink(dualis_nfs *h, const char *path);
DUALIS_NFS_API int dualis_nfs_rename(dualis_nfs *h, const char *from, const char *to);
DUALIS_NFS_API int dualis_nfs_set_modified(dualis_nfs *h, const char *path, double modified);

#endif
