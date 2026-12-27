// One-way transition on the input thread. The GPU cannot paint its own
// warning. Use an opaque child of our host window with a retained background
// so even a late scanout, exposure or lost renderer cannot erase it.
#include <cairo.h>

static void stop_window_input(void) {
    output_stopped = 1;
    release_local();
    window_live = keyboard.armed = 0;
    delivery = (typeof(delivery)){0};
    const char title[] = "Zosimos - display stopped - input disabled";
    xcb_icccm_set_wm_name(display, window, XCB_ATOM_STRING, 8, sizeof title-1, title);
    xcb_change_property(display, XCB_PROP_MODE_REPLACE, window, atom("_NET_WM_NAME"),
                        atom("UTF8_STRING"), 8, sizeof title-1, title);
    xcb_flush(display);

    enum { width = 960, height = 104 };
    cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_RGB24, width, height);
    cairo_t *cr = cairo_create(surface);
    cairo_set_source_rgb(cr, .12, .09, .07);
    cairo_paint(cr);
    cairo_set_source_rgb(cr, 1, .77, .39);
    cairo_rectangle(cr, 0, 0, 8, height);
    cairo_fill(cr);
    cairo_select_font_face(cr, "sans", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD);
    cairo_set_font_size(cr, 23);
    cairo_move_to(cr, 30, 40);
    cairo_show_text(cr, "Display stopped. This picture is out of date. Input is disabled.");
    cairo_set_source_rgb(cr, 1, 1, 1);
    cairo_select_font_face(cr, "sans", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(cr, 19);
    cairo_move_to(cr, 30, 77);
    cairo_show_text(cr, "A save may still be in progress. Forcing an exit can lose work.");
    cairo_surface_flush(surface);
    if (cairo_status(cr) == CAIRO_STATUS_SUCCESS && cairo_surface_status(surface) == CAIRO_STATUS_SUCCESS) {
        xcb_pixmap_t image = xcb_generate_id(display);
        xcb_gcontext_t gc = xcb_generate_id(display);
        xcb_window_t banner = xcb_generate_id(display);
        xcb_create_pixmap(display, 24, image, window, width, height);
        xcb_create_gc(display, gc, image, 0, NULL);
        for (int y=0; y<height; y+=8) {
            const uint8_t *row = cairo_image_surface_get_data(surface)+y*cairo_image_surface_get_stride(surface);
            xcb_put_image(display, XCB_IMAGE_FORMAT_Z_PIXMAP, image, gc, width, 8, 0, y, 0, 24, width*8*4, row);
        }
        xcb_create_window(display, 24, banner, window, (W-width)/2, 56, width, height, 0,
                          XCB_WINDOW_CLASS_INPUT_OUTPUT, XCB_COPY_FROM_PARENT, XCB_CW_BACK_PIXMAP, &image);
        xcb_free_gc(display, gc);
        xcb_free_pixmap(display, image);
        xcb_map_window(display, banner);
        xcb_flush(display);
    }
    cairo_destroy(cr);
    cairo_surface_destroy(surface);
    if (test_input) puts("OUTPUT-STOPPED");
    finish_motion();
}
