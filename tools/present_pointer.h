// Input thread only. The guest draws the cursor. No host coordinates
// outside the window and no synthetic button down on return.
static struct {
    xcb_cursor_t blank;
    int hidden, active, clean, x, y;
    unsigned buttons, recenter, entered;
    int captured, toggle;
    enum { FREE_MOUSE, ARMING, ARMED, CONFIRMING, GRABBED } lease;
    gint64 renew, expiry;
} pointer;

static int ask_capture(uint8_t kind);

static void show_host_pointer(int show) {
    if (pointer.hidden == !show) return;
    if (!pointer.blank) {
        xcb_pixmap_t pixel = xcb_generate_id(display);
        xcb_gcontext_t gc = xcb_generate_id(display);
        xcb_create_pixmap(display, 1, pixel, window, 1, 1);
        xcb_create_gc(display, gc, pixel, XCB_GC_FOREGROUND, (uint32_t[]){0});
        xcb_poly_fill_rectangle(display, pixel, gc, 1, (xcb_rectangle_t[]){{0,0,1,1}});
        pointer.blank = xcb_generate_id(display);
        xcb_create_cursor(display, pointer.blank, pixel, pixel, 0,0,0,0,0,0,0,0);
        xcb_free_gc(display, gc);
        xcb_free_pixmap(display, pixel);
    }
    uint32_t cursor = show ? XCB_CURSOR_NONE : pointer.blank;
    xcb_change_window_attributes(display, window, XCB_CW_CURSOR, &cursor);
    xcb_flush(display);
    pointer.hidden = !show;
}

#define MOUSE_INTERFACE "org.qemu.Display1.Mouse"
#define MOUSE_CONSOLE "/org/qemu/Display1/Console_0"

static int mouse_mode(GDBusConnection *peer, int absolute) {
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) result = g_dbus_connection_call_sync(peer, NULL, MOUSE_CONSOLE,
        "org.freedesktop.DBus.Properties", "Get", g_variant_new("(ss)", MOUSE_INTERFACE, "IsAbsolute"),
        G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, 1000, NULL, &error);
    if (!result) return 0;
    g_autoptr(GVariant) mode = NULL;
    g_variant_get(result, "(v)", &mode);
    return g_variant_is_of_type(mode, G_VARIANT_TYPE_BOOLEAN) && g_variant_get_boolean(mode) == absolute;
}

static void mouse_send(GDBusConnection *peer, const char *method, GVariant *args) {
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) result = g_dbus_connection_call_sync(peer, NULL, MOUSE_CONSOLE,
        MOUSE_INTERFACE, method, args, G_VARIANT_TYPE_UNIT, G_DBUS_CALL_FLAGS_NONE, 1000, NULL, &error);
    if (!result && !input_stopping) fail(error->message);
}

static void clear_buttons(GDBusConnection *peer) {
    // Called only after the guest invalidates gestures and queued edges.
    for (unsigned i=0; i<5; ++i)
        if (sent_buttons & (1u<<i)) mouse_send(peer, "Release", g_variant_new("(u)", i));
    sent_buttons = 0;
    pointer.active = pointer.buttons = 0;
}

// A dead display peer cannot send its own releases. The new window first
// revokes the old route through HOST_RESET. Only a neutral X11 state on
// the new window may clear the three persistent virtual button levels.
static void start_buttons(GDBusConnection *peer) {
    if (pointer.clean) return;
    for (unsigned i=0; i<3; ++i) mouse_send(peer, "Release", g_variant_new("(u)", i));
    pointer.clean = 1;
}

static void capture_title(void) {
    const char *title = pointer.captured ? "Zosimos - mouse captured - F9 release / F10 toggle" :
                                           "Zosimos - mouse free - F10 capture / F9 release";
    xcb_icccm_set_wm_name(display, window, XCB_ATOM_STRING, 8, strlen(title), title);
    xcb_change_property(display, XCB_PROP_MODE_REPLACE, window, atom("_NET_WM_NAME"),
                        atom("UTF8_STRING"), 8, strlen(title), title);
    xcb_flush(display);
}

// Give the host its pointer back before waiting on the guest or the UI.
static void release_local(void) {
    pointer.toggle = 0;
    pointer.lease = FREE_MOUSE;
    pointer.renew = pointer.expiry = 0;
    if (pointer.captured) {
        xcb_ungrab_pointer(display, XCB_CURRENT_TIME);
        xcb_flush(display);
        pointer.captured = pointer.recenter = 0;
        capture_title();
        if (test_input) puts("FREE");
    }
    show_host_pointer(1);
}

static void leave_pointer(GDBusConnection *peer) {
    release_local();
    if (!pointer.active) return;
    host_change(HOST_LEAVE);
    if (lost_output()) return;
    clear_buttons(peer);
}

static void recenter(void) {
    pointer.recenter = xcb_warp_pointer(display, XCB_NONE, window, 0,0,0,0, W/2,H/2).sequence;
    xcb_flush(display);
}

static int capture_neutral(void) {
    xcb_get_input_focus_reply_t *focus = xcb_get_input_focus_reply(display, xcb_get_input_focus(display), NULL);
    xcb_query_pointer_reply_t *p = xcb_query_pointer_reply(display, xcb_query_pointer(display, window), NULL);
    int ready = focus && focus->focus == window && p && p->same_screen && !(p->mask & 0x1f00);
    free(focus);
    free(p);
    return ready;
}

static void capture_key(GDBusConnection *peer, uint8_t key, int down) {
    if (keyboard.code[key] == 67) {
        if (down) leave_pointer(peer);
        keyboard.held[key] = down ? 2 : 0;
        return;
    }
    if (down) {
        if (!keyboard.held[key]) {
            pointer.toggle = accepting_input();
            for (unsigned i=8; i<256; ++i)
                if (keyboard.code[i] == 67 && keyboard.held[i]) pointer.toggle = 0;
            keyboard.held[key] = 2; // local only
            if (pointer.toggle && !pointer.captured) {
                // Never queue this press behind an earlier recovery or
                // attach it to a reply from a cancelled attempt.
                if (pointer.lease != FREE_MOUSE || window_fd < 0) { release_local(); return; }
                begin_input();
                // A replacement may inherit a virtual button with no
                // surviving sender. Reset the old route first, then clear
                // the levels and drain their releases before asking.
                if (!pointer.clean) {
                    if (lost_output() || !mouse_mode(peer, 0) || !capture_neutral()) {
                        release_local();
                        return;
                    }
                    start_buttons(peer);
                    host_change(HOST_LEAVE);
                }
                if (lost_output() || !ask_capture(CAPTURE_ARM)) { release_local(); return; }
                pointer.lease = ARMING;
            }
        }
        return;
    }
    keyboard.held[key] = 0;
    if (!pointer.toggle) return;
    pointer.toggle = 0;
    if (pointer.captured) { leave_pointer(peer); return; }
    // The release may have arrived before the answer to the press.
    // Only a separate check after both can grant the X grab.
    if (!accepting_input()) release_local();
}

static void acquire_pointer(GDBusConnection *peer) {
    if (!accepting_input() || lost_output() || !mouse_mode(peer, 0)) { release_local(); return; }
    // Recheck at acquisition in case a focus change is already queued.
    if (!capture_neutral()) { release_local(); return; }
    if (lost_output() || g_get_monotonic_time() >= pointer.expiry) { release_local(); return; }
    uint16_t mask = XCB_EVENT_MASK_BUTTON_PRESS | XCB_EVENT_MASK_BUTTON_RELEASE |
                    XCB_EVENT_MASK_POINTER_MOTION | XCB_EVENT_MASK_LEAVE_WINDOW;
    xcb_grab_pointer_reply_t *grant = xcb_grab_pointer_reply(display,
        xcb_grab_pointer(display, 0, window, mask, XCB_GRAB_MODE_ASYNC, XCB_GRAB_MODE_ASYNC,
                         window, XCB_CURSOR_NONE, XCB_CURRENT_TIME), NULL);
    int granted = grant && grant->status == XCB_GRAB_STATUS_SUCCESS;
    free(grant);
    if (!granted) { release_local(); return; }
    pointer.lease = GRABBED;
    pointer.captured = pointer.active = 1;
    show_host_pointer(0);
    recenter();
    pointer.entered = pointer.recenter;
    capture_title();
    if (test_input) puts("CAPTURED");
}

static void handle_pointer(GDBusConnection *peer, unsigned type, const xcb_button_press_event_t *ev,
                           unsigned sequence) {
    if (relative && (!pointer.captured || (int32_t)(sequence-pointer.entered) < 0)) return;
    int x = ev->event_x, y = ev->event_y;
    if (!accepting_input() || x < 0 || y < 0 || x >= W || y >= H) {
        leave_pointer(peer);
        return;
    }
    int down = type == XCB_BUTTON_PRESS;
    // X buttons 1..5 map to QEMU's left, middle, right, up, down.
    unsigned code = ev->detail-1u;
    if (type != XCB_MOTION_NOTIFY &&
        (code >= 5 || down == !!(pointer.buttons & (1u<<code)))) return;
    if (!pointer.active) {
        if (ev->state & 0x1f00) return; // inherited press
        begin_input();
        if (lost_output() || !mouse_mode(peer, 1)) return;
        start_buttons(peer);
        show_host_pointer(0);
    }
    if (relative) {
        // Do not count the warp as movement. Earlier queued coordinates
        // still use the previous origin, even during a rapid reversal.
        if (pointer.recenter && (int32_t)(sequence-pointer.recenter) >= 0) {
            pointer.x = W/2;
            pointer.y = H/2;
            pointer.recenter = 0;
        }
        int dx = x-pointer.x, dy = y-pointer.y;
        if (dx || dy) enqueue(RELATIVE_MOVE, dx, dy);
        pointer.x = x;
        pointer.y = y;
        if (!pointer.recenter && (x < W/4 || x >= 3*W/4 || y < H/4 || y >= 3*H/4)) recenter();
    } else if (!pointer.active || x != pointer.x || y != pointer.y) {
        enqueue(ABSOLUTE_MOVE, x, y);
        pointer.x = x;
        pointer.y = y;
        pointer.active = 1;
    }
    if (type != XCB_MOTION_NOTIFY) {
        enqueue(BUTTON_CHANGE, code, down);
        pointer.buttons ^= 1u<<code;
    }
}
