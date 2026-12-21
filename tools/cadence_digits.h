// Shared by the two host probes for the unscaled cadence workload.
#include <stdint.h>
#include <stdio.h>
#include <time.h>

static uint32_t glyph[12];

static long long now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return 1000000000LL*t.tv_sec + t.tv_nsec;
}

// Fingerprint the ink above the caret. Reject unknown glyphs.
static uint32_t ink(const uint8_t *p, int stride, int step) {
    uint32_t hash = 2166136261u;
    for (int y = 0; y < 24; ++y)
        for (int x = 0; x < 13; ++x)
            hash = (hash ^ (p[y*stride + step*x] >= 120)) * 16777619u;
    return hash;
}

static int load_font(const char *path) {
    FILE *font = fopen(path, "rb");
    if (!font) return 0;
    for (int i = 0; i < 12; ++i) {
        uint8_t mask[13*28];
        if (fseek(font, ("0123456789 x"[i]-32)*sizeof mask, SEEK_SET) ||
            fread(mask, 1, sizeof mask, font) != sizeof mask) return 0;
        for (unsigned j = 0; j < sizeof mask; ++j) mask[j] = 14+210*mask[j]/255;
        glyph[i] = ink(mask, 13, 1);
        for (int j = 0; j < i; ++j) if (glyph[i] == glyph[j]) return 0;
    }
    fclose(font);
    return 1;
}

static int number(const uint8_t *p, int pitch) {
    int n = 0;
    for (int i = 0; i < 5; ++i) {
        uint32_t h = ink(p+i*13*4, pitch, 4);
        int digit = 0;
        while (digit < 10 && glyph[digit] != h) ++digit;
        if (digit == 10) return -1;
        n = n*10 + digit;
    }
    return n;
}
