// Shared native-scale X11 window. Only the interactive build requests keys.
#include <errno.h>
#include <poll.h>
#include <sys/eventfd.h>
#include <xcb/xcb_icccm.h>

static xcb_connection_t *display;
static xcb_window_t window;
#ifndef HOST_GTK
static int wake;
#endif

static xcb_atom_t atom(const char *name) {
    xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(display,
        xcb_intern_atom(display, 0, strlen(name), name), NULL);
    if (!r) fail("window property");
    xcb_atom_t id = r->atom;
    free(r);
    return id;
}

#ifdef HOST_INTERACTIVE
static void check_window(xcb_generic_event_t *ev);
#include "present_input.h"
#endif

static xcb_screen_t *open_screen(void) {
    int screen;
    display = xcb_connect(NULL, &screen);
    if (xcb_connection_has_error(display)) fail("cannot connect to X11");
    xcb_screen_iterator_t screens = xcb_setup_roots_iterator(xcb_get_setup(display));
    while (screen-- > 0) xcb_screen_next(&screens);
    xcb_screen_t *s = screens.data;
    if (!s || s->root_depth != 24 || s->width_in_pixels < W || s->height_in_pixels < H)
        fail("need a 24-bit desktop with room for native 1080p");
    return s;
}

static uint32_t window_events(void) {
    uint32_t mask = XCB_EVENT_MASK_STRUCTURE_NOTIFY;
#ifdef HOST_INTERACTIVE
    mask |= XCB_EVENT_MASK_FOCUS_CHANGE | XCB_EVENT_MASK_KEY_PRESS |
            XCB_EVENT_MASK_KEY_RELEASE | XCB_EVENT_MASK_KEYMAP_STATE | XCB_EVENT_MASK_EXPOSURE;
    if (window_fd >= 0)
        mask |= XCB_EVENT_MASK_BUTTON_PRESS | XCB_EVENT_MASK_BUTTON_RELEASE |
                XCB_EVENT_MASK_POINTER_MOTION | XCB_EVENT_MASK_LEAVE_WINDOW;
#endif
    return mask;
}

#ifndef HOST_GTK
static void create_window(void) {
    xcb_screen_t *s = open_screen();
    window = xcb_generate_id(display);
    uint32_t mask = window_events();
    xcb_create_window(display, 24, window, s->root, 0,0,W,H,0, XCB_WINDOW_CLASS_INPUT_OUTPUT,
                      s->root_visual, XCB_CW_EVENT_MASK, &mask);
#ifdef HOST_INTERACTIVE
    load_keys();
    const char title[] = "Zosimos - Vulkan";
#else
    const char title[] = "Zosimos - paired display benchmark";
#endif
    xcb_icccm_set_wm_name(display, window, XCB_ATOM_STRING, 8, sizeof title-1, title);
    xcb_size_hints_t size = {0};
    xcb_icccm_size_hints_set_min_size(&size, W,H);
    xcb_icccm_size_hints_set_max_size(&size, W,H);
    xcb_icccm_set_wm_normal_hints(display, window, &size);
    uint32_t pid = getpid();
#ifdef HOST_INTERACTIVE
    uint32_t dialog = atom("_NET_WM_WINDOW_TYPE_NORMAL");
#else
    uint32_t dialog = atom("_NET_WM_WINDOW_TYPE_DIALOG");
#endif
    xcb_change_property(display, XCB_PROP_MODE_REPLACE, window, atom("_NET_WM_PID"), XCB_ATOM_CARDINAL, 32, 1, &pid);
    xcb_change_property(display, XCB_PROP_MODE_REPLACE, window, atom("_NET_WM_WINDOW_TYPE"), XCB_ATOM_ATOM, 32, 1, &dialog);
    wake = eventfd(0, EFD_CLOEXEC);
    if (wake < 0) fail("eventfd");
}
#endif

static void check_window(xcb_generic_event_t *ev) {
    if (!ev->response_type) {
        fprintf(stderr, "presenter X11 error %u\n", ((xcb_generic_error_t *)ev)->error_code);
        fail("X11 request failed");
    }
    if (ev->response_type == XCB_UNMAP_NOTIFY) fail("window unmapped");
    if (ev->response_type == XCB_CONFIGURE_NOTIFY) {
        xcb_configure_notify_event_t *size = (void *)ev;
        if (size->width != W || size->height != H) fail("window resized");
    }
}
