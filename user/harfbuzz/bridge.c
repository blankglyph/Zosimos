// Only this adapter knows the library types. The single-threaded view
// keeps immutable font data and its reusable buffer for its whole lifetime.
#include <hb.h>
#include <hb-ot.h>
#include <stdint.h>

#define FACES 4
static hb_font_t *fonts[FACES];
static hb_buffer_t *buffer;

int32_t open_face(uint32_t slot, const char *bytes, uint32_t size, int32_t scale) {
    if (slot >= FACES || fonts[slot] || scale <= 0) return 0;
    if (!buffer) buffer = hb_buffer_create();
    hb_blob_t *blob = hb_blob_create(bytes, size, HB_MEMORY_MODE_READONLY, NULL, NULL);
    hb_face_t *face = hb_face_create(blob, 0);
    hb_font_t *font = hb_font_create(face);
    hb_blob_destroy(blob);
    int ok = hb_face_get_glyph_count(face) && font != hb_font_get_empty()
        && hb_buffer_allocation_successful(buffer);
    hb_face_destroy(face);
    if (!ok) {
        hb_font_destroy(font);
        return 0;
    }
    hb_ot_font_set_funcs(font);
    hb_font_set_scale(font, scale, scale);
    fonts[slot] = font;
    return 1;
}

struct glyph {
    uint32_t id, source_byte;
    int32_t advance, offset_x, offset_y;
};
_Static_assert(sizeof(struct glyph) == 20, "Odin glyph stride");

// A negative result is a processing error or a scratch capacity limit.
// The caller checks missing glyphs and decides whether to retry a face.
int32_t shape_range(uint32_t slot, const char *source, int32_t size,
                    uint32_t first, int32_t length, const char *script,
                    const char *language, int32_t language_size,
                    int32_t rtl, int32_t ligatures, struct glyph *out, uint32_t capacity) {
    if (slot >= FACES || !fonts[slot]) return -1;
    hb_buffer_reset(buffer);
    hb_buffer_add_utf8(buffer, source, size, first, length);
    hb_buffer_set_direction(buffer, rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR);
    hb_buffer_set_script(buffer, hb_script_from_string(script, 4));
    hb_buffer_set_language(buffer, hb_language_from_string(language, language_size));
    const hb_feature_t plain[] = {
        {HB_TAG('l','i','g','a'), 0, HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END},
        {HB_TAG('c','l','i','g'), 0, HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END}
    };
    if (!hb_buffer_allocation_successful(buffer) ||
        !hb_shape_full(fonts[slot], buffer, plain, ligatures ? 0 : 2, NULL) ||
        !hb_buffer_allocation_successful(buffer)) return -1;
    unsigned n;
    const hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buffer, &n);
    if (n > capacity) return -2;
    const hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buffer, NULL);
    if (!n || !info || !pos) return -1;
    for (unsigned i = 0; i < n; ++i)
        out[i] = (struct glyph){info[i].codepoint, info[i].cluster, pos[i].x_advance,
                                pos[i].x_offset, pos[i].y_offset};
    return (int32_t)n;
}
