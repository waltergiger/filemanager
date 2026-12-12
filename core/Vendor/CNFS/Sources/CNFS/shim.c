#include "include/dualis_nfs.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifdef _WIN32
#include <win32/win32_compat.h>
#define S_ISDIR(m) (((m) & 0170000) == 0040000)
#define S_ISREG(m) (((m) & 0170000) == 0100000)
#define S_ISLNK(m) (((m) & 0170000) == 0120000)
typedef long suseconds_t;
#else
#include <sys/time.h>
#endif

#include "libnfs/include/nfsc/libnfs.h"

struct dualis_nfs {
    struct nfs_context *nfs;
};

static int kind_of_mode(uint64_t mode) {
    if (S_ISDIR(mode)) return 1;
    if (S_ISREG(mode)) return 0;
    return 2;
}

int dualis_nfs_open(const struct dualis_nfs_options *o, dualis_nfs **out, char *error, size_t error_size) {
    struct nfs_context *nfs = nfs_init_context();
    if (nfs == NULL) return -ENOMEM;
    nfs_set_version(nfs, o->version == 4 ? 4 : 3);
    if (o->nfs_port > 0) nfs_set_nfsport(nfs, o->nfs_port);
    if (o->mount_port > 0) nfs_set_mountport(nfs, o->mount_port);
    if (o->uid >= 0) nfs_set_uid(nfs, o->uid);
    if (o->gid >= 0) nfs_set_gid(nfs, o->gid);
    /* Bounds every request, so a server that stops answering cannot hold the calling thread. */
    nfs_set_timeout(nfs, o->timeout_ms);
    /* One reconnect attempt; after that the caller sees the failure and the volume goes offline. */
    nfs_set_autoreconnect(nfs, 1);
    int rc = nfs_mount(nfs, o->server, o->export_path);
    if (rc != 0) {
        if (error != NULL && error_size > 0) snprintf(error, error_size, "%s", nfs_get_error(nfs) ? nfs_get_error(nfs) : "");
        nfs_destroy_context(nfs);
        return rc < 0 ? rc : -EIO;
    }
    dualis_nfs *h = calloc(1, sizeof(*h));
    if (h == NULL) {
        nfs_destroy_context(nfs);
        return -ENOMEM;
    }
    h->nfs = nfs;
    *out = h;
    return 0;
}

void dualis_nfs_close(dualis_nfs *h) {
    if (h == NULL) return;
    nfs_destroy_context(h->nfs);
    free(h);
}

void dualis_nfs_set_timeout(dualis_nfs *h, int timeout_ms) { nfs_set_timeout(h->nfs, timeout_ms); }

const char *dualis_nfs_error(dualis_nfs *h) {
    const char *e = nfs_get_error(h->nfs);
    return e ? e : "";
}

int dualis_nfs_list(dualis_nfs *h, const char *path, dualis_nfs_entry each, void *context) {
    struct nfsdir *dir = NULL;
    int rc = nfs_opendir(h->nfs, path, &dir);
    if (rc != 0) return rc;
    struct nfsdirent *e;
    while ((e = nfs_readdir(h->nfs, dir)) != NULL) {
        if (strcmp(e->name, ".") == 0 || strcmp(e->name, "..") == 0) continue;
        struct dualis_nfs_stat st;
        /* The listing reports a link as a link; what it points to decides whether it opens as a folder. */
        st.is_link = S_ISLNK(e->mode) || e->type == 5;
        st.kind = e->type == 2 ? 1 : e->type == 1 ? 0 : 2;
        st.mode = e->mode & 07777;
        st.size = e->size;
        st.modified = (double)e->mtime.tv_sec + (double)e->mtime_nsec / 1e9;
        if (st.is_link) {
            size_t n = strlen(path) + strlen(e->name) + 2;
            char *full = malloc(n);
            struct nfs_stat_64 target;
            if (full != NULL) {
                snprintf(full, n, "%s/%s", strcmp(path, "/") == 0 ? "" : path, e->name);
                if (nfs_stat64(h->nfs, full, &target) == 0) {
                    st.kind = kind_of_mode(target.nfs_mode);
                    st.size = target.nfs_size;
                }
                free(full);
            }
        }
        each(context, e->name, &st);
    }
    nfs_closedir(h->nfs, dir);
    return 0;
}

int dualis_nfs_stat_path(dualis_nfs *h, const char *path, struct dualis_nfs_stat *st) {
    struct nfs_stat_64 own, target;
    int rc = nfs_lstat64(h->nfs, path, &own);
    if (rc != 0) return rc;
    st->is_link = S_ISLNK(own.nfs_mode);
    if (st->is_link && nfs_stat64(h->nfs, path, &target) == 0) own = target;
    st->kind = kind_of_mode(own.nfs_mode);
    st->mode = (uint32_t)(own.nfs_mode & 07777);
    st->size = own.nfs_size;
    st->modified = (double)own.nfs_mtime + (double)own.nfs_mtime_nsec / 1e9;
    return 0;
}

int dualis_nfs_read(dualis_nfs *h, const char *path, uint64_t offset, void *buffer, size_t length) {
    struct nfsfh *fh = NULL;
    int rc = nfs_open(h->nfs, path, O_RDONLY, &fh);
    if (rc != 0) return rc;
    size_t done = 0;
    while (done < length) {
        rc = nfs_pread(h->nfs, fh, (char *)buffer + done, length - done, offset + done);
        if (rc <= 0) break;
        done += (size_t)rc;
    }
    nfs_close(h->nfs, fh);
    return rc < 0 ? rc : (int)done;
}

int dualis_nfs_write(dualis_nfs *h, const char *path, uint64_t offset, const void *buffer, size_t length) {
    struct nfsfh *fh = NULL;
    int rc = offset == 0 ? nfs_open2(h->nfs, path, O_WRONLY | O_CREAT | O_TRUNC, 0644, &fh) : nfs_open(h->nfs, path, O_WRONLY, &fh);
    if (rc != 0) return rc;
    size_t done = 0;
    while (done < length) {
        rc = nfs_pwrite(h->nfs, fh, (const char *)buffer + done, length - done, offset + done);
        if (rc <= 0) {
            if (rc == 0) rc = -EIO;
            break;
        }
        done += (size_t)rc;
    }
    int closed = nfs_close(h->nfs, fh);
    if (rc < 0) return rc;
    return closed != 0 ? closed : (int)done;
}

int dualis_nfs_mkdir(dualis_nfs *h, const char *path) { return nfs_mkdir2(h->nfs, path, 0755); }
int dualis_nfs_rmdir(dualis_nfs *h, const char *path) { return nfs_rmdir(h->nfs, path); }
int dualis_nfs_unlink(dualis_nfs *h, const char *path) { return nfs_unlink(h->nfs, path); }
int dualis_nfs_rename(dualis_nfs *h, const char *from, const char *to) { return nfs_rename(h->nfs, from, to); }

int dualis_nfs_set_modified(dualis_nfs *h, const char *path, double modified) {
    struct timeval times[2];
    times[0].tv_sec = (time_t)modified;
    times[0].tv_usec = (suseconds_t)((modified - (double)(time_t)modified) * 1e6);
    times[1] = times[0];
    return nfs_utimes(h->nfs, path, times);
}
