// Only loaded by opt-in GTK diagnostics. Identify the pixels of
// each new QEMU image and each Cairo paint using the same two regions as
// the X11 observer. No image, address or user text is written to the log.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <gtk/gtk.h>
#include <stdatomic.h>
#include <stdlib.h>

#include "cadence_digits.h"

static cairo_surface_t *(*create_image)(unsigned char *, cairo_format_t, int, int, int);
static void (*paint_image)(cairo_t *);
static void (*queue_area)(GtkWidget *, gint, gint, gint, gint);
static atomic_uint events;
static int installed;

__attribute__((constructor)) static void init_probe(void) {
    create_image = dlsym(RTLD_NEXT, "cairo_image_surface_create_for_data");
    paint_image = dlsym(RTLD_NEXT, "cairo_paint");
    queue_area = dlsym(RTLD_NEXT, "gtk_widget_queue_draw_area");
    // The installed workload runs QEMU in a disposable kit directory.
    const char *font = getenv("ZOSIMOS_SCROLL_FONT");
    installed = font != NULL;
    if (!create_image || !paint_image || !queue_area ||
        !load_font(installed ? font : "user/console/ascii.bin")) {
        fputs("cadence: cannot load GTK/Cairo functions or test font\n", stderr);
        _Exit(1);
    }
}

static int reserve_marker(void) {
    unsigned index = atomic_fetch_add(&events, 1);
    unsigned limit = installed ? 24576 : 2048;
    if (index == limit) fputs("Z overflow\n", stderr);
    return index < limit;
}

// A mapped widget can still be obscured. Reject known unavailability
// even if the X11 sampler is off. Never show, resize or focus the window.
static int available = -1;

static void view_state(GtkWidget *widget, gpointer unused G_GNUC_UNUSED) {
    GdkWindow *w = gtk_widget_get_window(widget);
    GdkWindow *top = w ? gdk_window_get_toplevel(w) : NULL;
    int width = gtk_widget_get_allocated_width(widget);
    int height = gtk_widget_get_allocated_height(widget);
    int ready = gtk_widget_get_mapped(widget) && top && gdk_window_is_viewable(w) &&
                !(gdk_window_get_state(top) & (GDK_WINDOW_STATE_ICONIFIED | GDK_WINDOW_STATE_WITHDRAWN)) &&
                width >= 1920 && height >= 1080;
    if (ready != available && reserve_marker()) {
        available = ready;
        fprintf(stderr, "Z V %lld %d %d %d\n", now(), ready, width, height);
    }
}

// QEMU may request a redraw on both a surface change and a flush.
// GDK's estimate and counter describe its drawing clock, never scanout.
void gtk_widget_queue_draw_area(GtkWidget *widget, gint x, gint y, gint width, gint height) {
    queue_area(widget, x, y, width, height);
    if (width < 1920 || height < 1080 || !GTK_IS_DRAWING_AREA(widget)) return;
    if (installed) {
        if (available < 0) {
            g_signal_connect_after(widget, "map", G_CALLBACK(view_state), NULL);
            g_signal_connect_after(widget, "unmap", G_CALLBACK(view_state), NULL);
        }
        view_state(widget, NULL);
    }
    GdkFrameClock *clock = gtk_widget_get_frame_clock(widget);
    if (!clock || !reserve_marker()) return;
    gint64 interval = 0;
    gdk_frame_clock_get_refresh_info(clock, g_get_monotonic_time(), &interval, NULL);
    fprintf(stderr, "Z Q %lld %" G_GINT64_FORMAT " %" G_GINT64_FORMAT "\n",
            now(), gdk_frame_clock_get_frame_counter(clock), interval);
}

// A source can be painted at an offset in a taller window. Count a
// region only if the clip includes it in full at the expected scale.
static int covers(cairo_rectangle_list_t *clip, cairo_matrix_t m, int x, int y, int w, int h) {
    if (m.xx != 1 || m.yy != 1 || m.xy || m.yx || clip->status) return 0;
    for (int i = 0; i < clip->num_rectangles; ++i) {
        cairo_rectangle_t r = clip->rectangles[i];
        r.x += m.x0;
        r.y += m.y0;
        if (r.x <= x && r.y <= y && r.x+r.width >= x+w && r.y+r.height >= y+h) return 1;
    }
    return 0;
}

static void observe(cairo_surface_t *s, cairo_t *cr, long long start, long long end) {
    if (cairo_surface_get_type(s) != CAIRO_SURFACE_TYPE_IMAGE ||
        cairo_image_surface_get_width(s) != 1920 || cairo_image_surface_get_height(s) != 1080 ||
        cairo_image_surface_get_format(s) != CAIRO_FORMAT_RGB24) return;
    if (!reserve_marker()) return;

    int strip = 1, cell = 1;
    if (cr) {
        cairo_matrix_t matrix;
        cairo_pattern_get_matrix(cairo_get_source(cr), &matrix);
        cairo_rectangle_list_t *clip = cairo_copy_clip_rectangle_list(cr);
        strip = !cairo_status(cr) && covers(clip, matrix, 1034, 460, 65, 196);
        cell = !cairo_status(cr) && covers(clip, matrix, 431, 488, 13, 24);
        cairo_rectangle_list_destroy(clip);
    }
    int pitch = cairo_image_surface_get_stride(s);
    const uint8_t *data = cairo_image_surface_get_data(s);
    int id = -1, key = -1;
    if (data && pitch == 1920*4) {
        if (strip) {
            int first = number(data+460*pitch+1034*4+2, pitch);
            for (int i = 1; first > 0 && i < 7; ++i) {
                if (number(data+(460+28*i)*pitch+1034*4+2, pitch) != first+i) first = -1;
            }
            if (first > 0) id = first+6;
        }
        if (cell) {
            uint32_t h = ink(data+488*pitch+431*4+2, pitch, 4);
            key = h == glyph[10] ? 0 : h == glyph[11] ? 1 : -1;
        }
    }
    if (installed && !cr && id > 0) {
        char flags[8] = {0};
        for (int i = 0; i < 7; ++i) {
            uint32_t h = ink(data+(460+28*i)*pitch+(1034+65)*4+2, pitch, 4);
            flags[i] = h == glyph[10] ? '0' : h == glyph[11] ? '1' : '?';
        }
        fprintf(stderr, "Z S %lld %lld %d %d %s\n", start, end, id, key, flags);
    } else {
        fprintf(stderr, "Z %c %lld %lld %d %d\n", cr ? 'P' : 'S', start, end, id, key);
    }
}

cairo_surface_t *cairo_image_surface_create_for_data(unsigned char *data, cairo_format_t format,
                                                    int width, int height, int stride) {
    cairo_surface_t *s = create_image(data, format, width, height, stride);
    long long stamp = now();
    observe(s, NULL, stamp, stamp);
    return s;
}

void cairo_paint(cairo_t *cr) {
    long long start = now();
    paint_image(cr);
    long long end = now();
    cairo_surface_t *s;
    if (cairo_pattern_get_surface(cairo_get_source(cr), &s) == CAIRO_STATUS_SUCCESS)
        observe(s, cr, start, end);
}
