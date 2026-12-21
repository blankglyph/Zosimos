// Optional X11 probe for tools/cadence.py. Only read the QEMU process's
// window. Sample the line numbers and the typed cell, never the desktop.
// An X image is a window observation, not proof of physical presentation.
#define _POSIX_C_SOURCE 200809L
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <xcb/present.h>
#include <xcb/xcb.h>

#include "cadence_digits.h"

static xcb_connection_t *display;
static xcb_window_t observed;

static xcb_atom_t atom(const char *key) {
    xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(display,
        xcb_intern_atom(display, 1, strlen(key), key), NULL);
    xcb_atom_t a = r ? r->atom : 0;
    free(r);
    return a;
}

static xcb_window_t find_window(xcb_window_t root, unsigned pid) {
    xcb_atom_t owner = atom("_NET_WM_PID");
    xcb_get_property_reply_t *list = xcb_get_property_reply(display,
        xcb_get_property(display, 0, root, atom("_NET_CLIENT_LIST"), XCB_ATOM_WINDOW, 0, 4096), NULL);
    if (!list || list->format != 32 || !owner) return 0;
    xcb_window_t *windows = xcb_get_property_value(list), result = 0;
    for (unsigned i = 0; i < list->value_len; ++i) {
        xcb_get_property_reply_t *r = xcb_get_property_reply(display,
            xcb_get_property(display, 0, windows[i], owner, XCB_ATOM_CARDINAL, 0, 1), NULL);
        if (r && r->format == 32 && r->value_len == 1 &&
            *(uint32_t *)xcb_get_property_value(r) == pid) {
            xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(display,
                xcb_get_geometry(display, windows[i]), NULL);
            if (g && g->width >= 1920 && g->height >= 1080) result = windows[i];
            free(g);
        }
        free(r);
    }
    free(list);
    return result;
}

static xcb_get_image_cookie_t read_area(xcb_window_t w, int x, int y, int width, int height) {
    return xcb_get_image(display, XCB_IMAGE_FORMAT_Z_PIXMAP, w, x, y, width, height, ~0u);
}

static xcb_get_image_reply_t *image(xcb_get_image_cookie_t request, int pixels) {
    xcb_generic_error_t *error = NULL;
    xcb_get_image_reply_t *r = xcb_get_image_reply(display, request, &error);
    if (!r || xcb_get_image_data_length(r) != pixels*4) {
        long long stamp = now();
        xcb_get_window_attributes_reply_t *state = xcb_get_window_attributes_reply(display,
            xcb_get_window_attributes(display, observed), NULL);
        xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(display, xcb_get_geometry(display, observed), NULL);
        printf("E %lld error=%d map=%d width=%d height=%d\n", stamp,
               error ? error->error_code : 0, state ? state->map_state : -1,
               g ? g->width : -1, g ? g->height : -1);
        fprintf(stderr, "X11 image expected %d bytes, got %d (X error %d, connection %d)\n",
                pixels*4, r ? xcb_get_image_data_length(r) : 0,
                error ? error->error_code : 0, xcb_connection_has_error(display));
        exit(1);
    }
    return r;
}

int main(int argc, char **argv) {
    int screen;
    int timing = argc == 3 && !strcmp(argv[2], "--timing");
    if ((!timing && argc != 2) || atoi(argv[1]) <= 0 || !load_font("user/console/ascii.bin")) return 1;
    int strip = timing ? 78 : 65;
    display = xcb_connect(NULL, &screen);
    if (xcb_connection_has_error(display)) return 1;
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(xcb_get_setup(display));
    while (screen-- > 0) xcb_screen_next(&it);
    xcb_window_t w = find_window(it.data->root, atoi(argv[1]));
    observed = w;
    if (!w) {
        fprintf(stderr, "No unscaled QEMU window for PID %s\n", argv[1]);
        return 1;
    }
    xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(display, xcb_get_geometry(display, w), NULL);
    if (!g) return 1;
    // Locate the seven known warm-up lines even with client decorations.
    int dx = -1, dy = -1;
    int width = 65+g->width-1920, height = 196+g->height-1080;
    if (width < 65 || height < 196 || width > 320 || height > 512) return 1;
    xcb_get_image_reply_t *initial = image(read_area(w, 1034, 460, width, height), width*height);
    for (int y = 0; y <= height-196; ++y) {
        for (int x = 0; x <= width-65; ++x) {
            const uint8_t *p = xcb_get_image_data(initial) + 4*(y*width+x) + 2;
            int i = 0;
            while (i < 7 && number(p+4*i*28*width, 4*width) == i+1) ++i;
            if (i == 7) { dx = x; dy = y; }
        }
    }
    free(initial);
    if (dx < 0) {
        fprintf(stderr, "Cannot match unscaled QEMU warm-up text in %ux%u window\n", g->width, g->height);
        return 1;
    }
    free(g);
    const xcb_query_extension_reply_t *ext = xcb_get_extension_data(display, &xcb_present_id);
    if (ext && ext->present) {
        free(xcb_present_query_version_reply(display, xcb_present_query_version(display, 1, 0), NULL));
        xcb_generic_error_t *error = xcb_request_check(display, xcb_present_select_input_checked(
            display, xcb_generate_id(display), w, XCB_PRESENT_EVENT_MASK_COMPLETE_NOTIFY));
        if (error) { free(error); return 1; }
    }
    struct pollfd stop = {.fd = 0, .events = POLLIN};
    while (poll(&stop, 1, 0) == 0 && !xcb_connection_has_error(display)) {
        xcb_generic_event_t *event;
        while ((event = xcb_poll_for_event(display))) {
            if ((event->response_type & 127) == XCB_GE_GENERIC && ext && ext->present) {
                xcb_present_complete_notify_event_t *p = (void *)event;
                if (p->extension == ext->major_opcode && p->event_type == XCB_PRESENT_EVENT_COMPLETE_NOTIFY &&
                    p->kind == XCB_PRESENT_COMPLETE_KIND_PIXMAP && p->window == w)
                    printf("P %lld %llu %llu %u %u\n", now(), (unsigned long long)p->ust,
                           (unsigned long long)p->msc, p->serial, p->mode);
            }
            free(event);
        }
        long long start = now();
        xcb_get_image_cookie_t lines = read_area(w, dx+1034, dy+460, strip, 196);
        xcb_get_image_cookie_t typed = read_area(w, dx+431, dy+488, 13, 24);
        xcb_get_image_reply_t *a = image(lines, strip*196), *b = image(typed, 13*24);
        long long end = now();
        uint32_t key = ink(xcb_get_image_data(b)+2, 13*4, 4);
        printf("S %lld %lld %d", start, end, key == glyph[10] ? 0 : key == glyph[11] ? 1 : -1);
        const uint8_t *first = xcb_get_image_data(a)+2;
        for (int i = 0; i < 7; ++i)
            printf(" %d", number(first+4*i*28*strip, strip*4));
        if (timing) {
            // Read the late-start flag from the very same seven rows.
            putchar(' ');
            for (int i = 0; i < 7; ++i) {
                uint32_t flag = ink(first+4*(i*28*strip+65), strip*4, 4);
                putchar(flag == glyph[10] ? '0' : flag == glyph[11] ? '1' : '?');
            }
        }
        putchar('\n');
        free(a);
        free(b);
        long long wait = 2000000 - (now()-start);
        if (wait > 0) nanosleep(&(struct timespec){.tv_nsec=wait}, NULL);
    }
    int failed = xcb_connection_has_error(display);
    if (failed) printf("E %lld connection=%d\n", now(), failed);
    xcb_disconnect(display);
    if (failed) return 1;
    return 0;
}
