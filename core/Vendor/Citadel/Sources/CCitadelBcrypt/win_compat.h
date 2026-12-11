#ifndef CITADEL_WIN_COMPAT_H
#define CITADEL_WIN_COMPAT_H
#ifdef _WIN32
#define _CRT_RAND_S
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
typedef uint8_t u_int8_t;
typedef uint16_t u_int16_t;
typedef uint32_t u_int32_t;
typedef uint64_t u_int64_t;
/* volatile pointer: the compiler must not drop the wipe of a buffer that is not read again */
static inline void explicit_bzero(void *p, size_t n) { volatile unsigned char *v = (volatile unsigned char *)p; while (n--) *v++ = 0; }
static inline int getentropy(void *buf, size_t n) {
    unsigned char *out = (unsigned char *)buf;
    for (size_t i = 0; i < n; i++) { unsigned int r; if (rand_s(&r) != 0) return -1; out[i] = (unsigned char)r; }
    return 0;
}
#endif
#endif
