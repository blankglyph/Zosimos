// Private scratch allocator for one single-threaded diagnostic view.
// The pool lifetime is the view's lifetime. Use 16-byte units and coalesce
// free neighbors on the next search. No kernel or general allocator hooks.
#include <stddef.h>
#include <stdint.h>
#include <string.h>

typedef struct { size_t units, used; } Block;
_Static_assert(sizeof(Block) == 16, "alignment unit");
#define UNITS (256 * 1024 / sizeof(Block))
static _Alignas(16) Block pool[UNITS];
static int exhausted;

int allocation_failed(void) {
    int failed = exhausted;
    exhausted = 0;
    return failed;
}

void *hb_malloc_impl(size_t bytes) {
    if (!pool[0].units) pool[0].units = UNITS;
    if (bytes <= sizeof(pool) - sizeof(Block)) {
        size_t need = 2 + (bytes ? bytes - 1 : 0) / sizeof(Block);
        for (Block *p = pool; p < pool + UNITS; p += p->units) {
            if (p->used) continue;
            while (p + p->units < pool + UNITS && !p[p->units].used)
                p->units += p[p->units].units;
            if (p->units < need) continue;
            if (p->units > need) p[need] = (Block){p->units - need, 0};
            *p = (Block){need, 1};
            return p + 1;
        }
    }
    exhausted = 1;
    return NULL;
}

void hb_free_impl(void *ptr) {
    if (ptr) ((Block *)ptr)[-1].used = 0;
}

void *hb_calloc_impl(size_t count, size_t bytes) {
    if (bytes && count > SIZE_MAX / bytes) {
        exhausted = 1;
        return NULL;
    }
    void *p = hb_malloc_impl(count * bytes);
    return p ? memset(p, 0, count * bytes) : NULL;
}

void *hb_realloc_impl(void *ptr, size_t bytes) {
    if (!ptr) return hb_malloc_impl(bytes);
    if (!bytes) { hb_free_impl(ptr); return NULL; }
    size_t old = (((Block *)ptr)[-1].units - 1) * sizeof(Block);
    if (old >= bytes) return ptr;
    void *p = hb_malloc_impl(bytes);
    if (p) {
        memcpy(p, ptr, old);
        hb_free_impl(ptr);
    }
    return p;
}

// Odin already provides memcpy, memmove and memset. These are the remaining
// support functions reached by HarfBuzz's horizontal OpenType shaper.
size_t strlen(const char *s) {
    size_t n = 0;
    while (s[n]) ++n;
    return n;
}

int strncmp(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        int d = (unsigned char)a[i] - (unsigned char)b[i];
        if (d || !a[i]) return d;
    }
    return 0;
}

int strcmp(const char *a, const char *b) { return strncmp(a, b, SIZE_MAX); }

char *strchr(const char *s, int c) {
    do {
        if (*s == (char)c) return (char *)s;
    } while (*s++);
    return NULL;
}

char *strstr(const char *s, const char *part) {
    size_t n = strlen(part);
    if (!n) return (char *)s;
    for (; *s; ++s) if (!strncmp(s, part, n)) return (char *)s;
    return NULL;
}

double floor(double x) { return __builtin_floor(x); }
float floorf(float x) { return __builtin_floorf(x); }
float ceilf(float x) { return __builtin_ceilf(x); }
double fabs(double x) { return __builtin_fabs(x); }
float fabsf(float x) { return __builtin_fabsf(x); }
