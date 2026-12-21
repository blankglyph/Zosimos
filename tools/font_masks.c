// Host-only fixture. The guest can exercise shaping without choosing a
// production rasterizer. Store 32x32 masks with glyph origin at (8,24).
#include <ft2build.h>
#include FT_FREETYPE_H
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    FT_Library library;
    FT_Face face;
    if (argc != 3 || FT_Init_FreeType(&library) ||
        FT_New_Face(library, argv[1], 0, &face) ||
        FT_Set_Pixel_Sizes(face, 0, (unsigned)atoi(argv[2]))) return 1;
    for (FT_Long i = 0; i < face->num_glyphs; ++i) {
        if (FT_Load_Glyph(face, i, FT_LOAD_NO_HINTING | FT_LOAD_RENDER)) return 1;
        FT_GlyphSlot g = face->glyph;
        unsigned char mask[32][32] = {0};
        if (g->bitmap.pixel_mode != FT_PIXEL_MODE_GRAY) return 1;
        for (int j = 0; j < (int)g->bitmap.rows; ++j) {
            for (int k = 0; k < (int)g->bitmap.width; ++k) {
                int x = 8 + g->bitmap_left + k, y = 24 - g->bitmap_top + j;
                if (x < 0 || x >= 32 || y < 0 || y >= 32) {
                    fprintf(stderr, "%s glyph %ld outside test mask at %d,%d\n",argv[1],i,x,y);
                    return 1;
                }
                mask[y][x] = g->bitmap.buffer[j*g->bitmap.pitch+k];
            }
        }
        if (fwrite(mask, sizeof mask, 1, stdout) != 1) return 1;
    }
    FT_Done_Face(face);
    FT_Done_FreeType(library);
    return fflush(stdout) != 0;
}
