// Optional host-only comparison. Use trusted local fonts only. Neither
// library nor any font from this experiment enters the guest build.
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <hb.h>
#include <hb-ot.h>

#define KB_TEXT_SHAPE_NO_CRT
#define KB_TEXT_SHAPE_IMPLEMENTATION
#include <kb_text_shape.h>

static int valid_offset(const char *text, unsigned offset) {
    return offset < strlen(text) && ((unsigned char)text[offset] & 0xc0) != 0x80;
}

// Measure runs in their original paragraph. The first two have equal
// ASCII column counts. The last two vary only optional ligature features.
static int compare_layouts(hb_font_t *font) {
    const char *text = "file.ini WAVE.png office";
    const struct { unsigned first, size, features; } cases[] = {
        {0, 8, 0}, {9, 8, 0}, {18, 6, 0}, {18, 6, 2}
    };
    const hb_feature_t plain[] = {
        {HB_TAG('l','i','g','a'), 0, HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END},
        {HB_TAG('c','l','i','g'), 0, HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END},
    };
    hb_buffer_t *buf = hb_buffer_create();
    unsigned upem = hb_face_get_upem(hb_font_get_face(font));
    int ok = upem > 0;
    for (unsigned i = 0; i < sizeof cases / sizeof cases[0] && ok; ++i) {
        unsigned start = cases[i].first, len = cases[i].size;
        hb_buffer_reset(buf);
        hb_buffer_add_utf8(buf, text, -1, start, (int)len);
        hb_buffer_guess_segment_properties(buf);
        hb_shape(font, buf, plain, cases[i].features);
        unsigned count;
        hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buf, &count);
        hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buf, NULL);
        ok = hb_buffer_allocation_successful(buf) && count && info && pos;
        int64_t advance = 0;
        printf("  %.*s (%s): %u columns, %u glyphs, source bytes", (int)len,
               text+start, cases[i].features ? "liga/clig off" : "default", len, count);
        for (unsigned j = 0; ok && j < count; ++j) {
            unsigned at = info[j].cluster;
            ok = info[j].codepoint != 0 && at >= start && at < start+len;
            advance += pos[j].x_advance;
            printf(" %u", at);
        }
        printf(", natural advance %.3f px at 16 px/em\n", 16.0*advance/upem);
        ok &= advance > 0;
    }
    hb_buffer_destroy(buf);
    return ok;
}

static int probe(const char *path, const char *text) {
    hb_blob_t *blob = hb_blob_create_from_file_or_fail(path);
    if (!blob) {
        fprintf(stderr, "Cannot read %s\n", path);
        return 0;
    }
    unsigned size;
    const char *data = hb_blob_get_data(blob, &size);
    hb_face_t *face = hb_face_create(blob, 0);
    hb_font_t *font = hb_font_create(face);
    hb_ot_font_set_funcs(font);
    hb_buffer_t *buf = hb_buffer_create();
    hb_buffer_add_utf8(buf, text, -1, 0, -1);
    hb_buffer_guess_segment_properties(buf);
    hb_shape(font, buf, NULL, 0);
    unsigned count;
    hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buf, &count);
    hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buf, NULL);
    int ok = hb_buffer_allocation_successful(buf) && count && pos;
    printf("%s (%u bytes)\n  hb  ", text, size);
    for (unsigned i = 0; pos && i < count; ++i) {
        printf(" %u@%u+%d", info[i].codepoint, info[i].cluster, pos[i].x_advance);
        ok &= info[i].codepoint != 0 && valid_offset(text, info[i].cluster);
    }

    // Run the same bytes through Odin's vendored header. The source
    // indices and shaping clusters have different semantics.
    static _Alignas(64) unsigned char scratch[2*1024*1024];
    kbts_shape_context *ctx = kbts_PlaceShapeContextFixedMemory(scratch, sizeof scratch);
    printf("\n  kb  ");
    int produced = 0;
    if (ctx && size <= INT_MAX && kbts_ShapePushFontFromMemory(ctx, (void *)data, (int)size, 0)) {
        kbts_ShapeBegin(ctx, KBTS_DIRECTION_DONT_KNOW, KBTS_LANGUAGE_DONT_KNOW);
        kbts_ShapeUtf8(ctx, text, (int)strlen(text), KBTS_USER_ID_GENERATION_MODE_SOURCE_INDEX);
        kbts_ShapeEnd(ctx);
        kbts_run run;
        while (kbts_ShapeRun(ctx, &run)) {
            kbts_glyph *g;
            while (kbts_GlyphIteratorNext(&run.Glyphs, &g)) {
                kbts_shape_codepoint point;
                if (!kbts_ShapeGetShapeCodepoint(ctx, g->UserIdOrCodepointIndex, &point)) {
                    ok = 0;
                    continue;
                }
                printf(" %u@%d+%d", (unsigned)g->Id, point.UserId, g->AdvanceX);
                ok &= g->Id != 0 && valid_offset(text, (unsigned)point.UserId);
                produced++;
            }
        }
        ok &= kbts_ShapeError(ctx) == KBTS_SHAPE_ERROR_NONE;
    }
    printf("\n");
    if (strcmp(text, "office") == 0) ok &= compare_layouts(font);
    if (ctx) kbts_DestroyShapeContext(ctx);
    hb_buffer_destroy(buf);
    hb_font_destroy(font);
    hb_face_destroy(face);
    hb_blob_destroy(blob);
    return ok && produced;
}

int main(int argc, char **argv) {
    if (argc != 5) {
        fprintf(stderr, "Provide trusted Noto Sans, Arabic, Devanagari and Color Emoji fonts in that order.\n");
        return 2;
    }
    printf("HarfBuzz %s and kb_text_shape (glyph@source-byte+advance)\n", hb_version_string());
    int ok = probe(argv[1], "café");
    ok &= probe(argv[1], "cafe\u0301");
    ok &= probe(argv[1], "office");
    ok &= probe(argv[2], "سلام");
    ok &= probe(argv[3], "क्षि");
    ok &= probe(argv[4], "👩\u200d💻");
    return ok ? 0 : 1;
}
