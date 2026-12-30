// Software presentation for the paired guest. GTK owns the window and
// drawing. The same scoped X11 input thread as Vulkan stays independent
// of drawing time and sees events for this window alone.
#include <gtk/gtk.h>
#include <gdk/gdkx.h>

static GtkWidget *software_window;
static uint8_t software_pixels[BYTES];
static unsigned latest_image, painted_image;

static gboolean paint_frame(GtkWidget *widget, cairo_t *cr, gpointer unused) {
    if (gtk_widget_get_allocated_width(widget) != W ||
        gtk_widget_get_allocated_height(widget) != H || gtk_widget_get_scale_factor(widget) != 1)
        fail("GTK requires a native 1920 x 1080 viewport");
    cairo_surface_t *image = cairo_image_surface_create_for_data(software_pixels, CAIRO_FORMAT_RGB24,
                                                                W, H, PITCH);
    cairo_set_source_surface(cr, image, 0, 0);
    cairo_paint(cr);
    cairo_surface_destroy(image);
    if (cairo_status(cr) != CAIRO_STATUS_SUCCESS) fail("GTK drawing failed");
    painted_image = latest_image;
    return TRUE;
}

static void painted(GdkFrameClock *clock, gpointer unused) {
    if (painted_image) display_ready(painted_image);
}

static gboolean request_close(GtkWidget *widget, GdkEvent *event, gpointer unused) {
    if (session_stopped) _exit(CLOSE_INTERRUPTED);
    if (output_stopped) return TRUE;
    gtk_window_set_title(GTK_WINDOW(widget), "Zosimos - type shutdown in the guest to exit safely");
    return TRUE;
}

static void open_window(void) {
    gdk_set_allowed_backends("x11");
    // The input thread consumes the core stream for this one window.
    // GTK's default XI2 selection would take ordinary input first.
    gdk_disable_multidevice();
    if (!gtk_init_check(NULL, NULL)) fail("cannot open GTK X11 display");
    open_screen();
    software_window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    GtkWindow *top = GTK_WINDOW(software_window);
    gtk_window_set_title(top, "Zosimos - GTK");
    gtk_window_set_resizable(top, FALSE);
    gtk_widget_set_size_request(software_window, W, H);
    gtk_widget_set_app_paintable(software_window, TRUE);
    g_signal_connect(software_window, "draw", G_CALLBACK(paint_frame), NULL);
    g_signal_connect(software_window, "delete-event", G_CALLBACK(request_close), NULL);
    gtk_widget_realize(software_window);
    GdkWindow *surface = gtk_widget_get_window(software_window);
    window = gdk_x11_window_get_xid(surface);
    gdk_window_set_events(surface, GDK_EXPOSURE_MASK | GDK_STRUCTURE_MASK | GDK_FOCUS_CHANGE_MASK);
    // GTK also selects button presses implicitly. Give up that exclusive
    // selection on our own surface before the input connection takes it.
    XSelectInput(GDK_WINDOW_XDISPLAY(surface), window,
                 ExposureMask | StructureNotifyMask | PropertyChangeMask | FocusChangeMask);
    g_signal_connect(gdk_window_get_frame_clock(surface), "after-paint", G_CALLBACK(painted), NULL);
    gdk_display_sync(gdk_window_get_display(surface));
    uint32_t mask = window_events();
    if (xcb_request_check(display, xcb_change_window_attributes_checked(display, window,
                                                                       XCB_CW_EVENT_MASK, &mask)))
        fail("cannot subscribe to GTK window");
    load_keys();
    xcb_flush(display);
    gtk_widget_show(software_window);
}

static void publish(unsigned serial, const uint8_t *pixels) {
    // QEMU may reuse its mapping as soon as the synchronous reply goes
    // out. Keep one complete copy. Repaint requests need no further copy.
    if (pixels != software_pixels) memcpy(software_pixels, pixels, BYTES);
    latest_image = serial;
    gtk_widget_queue_draw(software_window);
}
