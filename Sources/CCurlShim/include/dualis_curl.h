#ifndef DUALIS_CURL_H
#define DUALIS_CURL_H
#include <stddef.h>

// libcurl's option setter is variadic, which Swift cannot call; this is the narrow, typed slice Dualis needs.
typedef struct {
    const char *url;
    const char *user;
    const char *password;
    int explicit_tls;      // AUTH TLS on a plain ftp:// URL; the transfer fails if the server cannot do it
    int verify_peer;       // 0 accepts any certificate
    const char *range;     // "from-to", or NULL
    const char *custom;    // replaces LIST, e.g. "MLSD"
    const char *quote1;    // raw commands sent after login, before any transfer
    const char *quote2;
    int nobody;            // commands only, no data connection
    const unsigned char *upload;
    long long upload_len;
    int has_upload;
    int append;
    long connect_timeout;  // seconds
    long stall_timeout;    // seconds without a single byte before giving up
} dualis_ftp_req;

typedef struct {
    int code;              // CURLcode
    long response;         // last FTP reply code
    unsigned char *data;   // malloc'd download, release with dualis_ftp_res_free
    size_t len;
} dualis_ftp_res;

void *dualis_ftp_new(void);
void dualis_ftp_free(void *handle);
dualis_ftp_res dualis_ftp_perform(void *handle, const dualis_ftp_req *req);
void dualis_ftp_res_free(dualis_ftp_res *res);
#endif
