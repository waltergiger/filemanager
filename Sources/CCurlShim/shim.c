#include "dualis_curl.h"
#include <curl/curl.h>
#include <stdlib.h>
#include <string.h>

typedef struct { unsigned char *data; size_t len, cap; } sink;
typedef struct { const unsigned char *data; size_t len, pos; } source;

static size_t on_write(char *ptr, size_t size, size_t n, void *ctx) {
    sink *s = ctx;
    size_t add = size * n;
    if (s->len + add > s->cap) {
        size_t cap = s->cap ? s->cap * 2 : 65536;
        while (cap < s->len + add) cap *= 2;
        unsigned char *grown = realloc(s->data, cap);
        if (!grown) return 0;
        s->data = grown;
        s->cap = cap;
    }
    memcpy(s->data + s->len, ptr, add);
    s->len += add;
    return add;
}

static size_t on_read(char *ptr, size_t size, size_t n, void *ctx) {
    source *s = ctx;
    size_t want = size * n, left = s->len - s->pos;
    if (want > left) want = left;
    memcpy(ptr, s->data + s->pos, want);
    s->pos += want;
    return want;
}

void *dualis_ftp_new(void) {
    static int ready = 0;
    if (!ready) { curl_global_init(CURL_GLOBAL_DEFAULT); ready = 1; }
    return curl_easy_init();
}

void dualis_ftp_free(void *handle) { if (handle) curl_easy_cleanup(handle); }

dualis_ftp_res dualis_ftp_perform(void *handle, const dualis_ftp_req *r) {
    dualis_ftp_res out = {0};
    CURL *c = handle;
    sink down = {0};
    source up = { r->upload, (size_t)r->upload_len, 0 };
    struct curl_slist *quote = NULL;

    // reset keeps the control connection alive but drops every option of the previous request
    curl_easy_reset(c);
    curl_easy_setopt(c, CURLOPT_URL, r->url);
    // only FTP may ever be spoken here, whatever a URL or a server reply says
    curl_easy_setopt(c, CURLOPT_PROTOCOLS_STR, "ftp,ftps");
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(c, CURLOPT_USERNAME, r->user);
    curl_easy_setopt(c, CURLOPT_PASSWORD, r->password);
    if (r->explicit_tls) curl_easy_setopt(c, CURLOPT_USE_SSL, (long)CURLUSESSL_ALL);
    // Servers insist that the data connection resumes the control connection's TLS session (it proves both belong to
    // the same client). The system libcurl cannot resume TLS 1.3 sessions, so FTPS is held at TLS 1.2.
    curl_easy_setopt(c, CURLOPT_SSLVERSION, (long)(CURL_SSLVERSION_TLSv1_2 | CURL_SSLVERSION_MAX_TLSv1_2));
    curl_easy_setopt(c, CURLOPT_SSL_VERIFYPEER, r->verify_peer ? 1L : 0L);
    curl_easy_setopt(c, CURLOPT_SSL_VERIFYHOST, r->verify_peer ? 2L : 0L);
    curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, r->connect_timeout);
    curl_easy_setopt(c, CURLOPT_FTP_RESPONSE_TIMEOUT, r->stall_timeout);
    curl_easy_setopt(c, CURLOPT_LOW_SPEED_LIMIT, 1L);
    curl_easy_setopt(c, CURLOPT_LOW_SPEED_TIME, r->stall_timeout);
    // the address in a PASV reply is ignored: a hostile or misconfigured server must not point the data connection elsewhere
    curl_easy_setopt(c, CURLOPT_FTP_SKIP_PASV_IP, 1L);
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, on_write);
    curl_easy_setopt(c, CURLOPT_WRITEDATA, &down);
    if (r->range) curl_easy_setopt(c, CURLOPT_RANGE, r->range);
    if (r->custom) curl_easy_setopt(c, CURLOPT_CUSTOMREQUEST, r->custom);
    if (r->nobody) curl_easy_setopt(c, CURLOPT_NOBODY, 1L);
    if (r->quote1) quote = curl_slist_append(quote, r->quote1);
    if (r->quote2) quote = curl_slist_append(quote, r->quote2);
    if (quote) curl_easy_setopt(c, CURLOPT_QUOTE, quote);
    if (r->has_upload) {
        curl_easy_setopt(c, CURLOPT_UPLOAD, 1L);
        curl_easy_setopt(c, CURLOPT_READFUNCTION, on_read);
        curl_easy_setopt(c, CURLOPT_READDATA, &up);
        curl_easy_setopt(c, CURLOPT_INFILESIZE_LARGE, (curl_off_t)r->upload_len);
        if (r->append) curl_easy_setopt(c, CURLOPT_APPEND, 1L);
    }

    out.code = (int)curl_easy_perform(c);
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &out.response);
    out.data = down.data;
    out.len = down.len;
    if (quote) curl_slist_free_all(quote);
    return out;
}

void dualis_ftp_res_free(dualis_ftp_res *res) {
    free(res->data);
    res->data = NULL;
    res->len = 0;
}
