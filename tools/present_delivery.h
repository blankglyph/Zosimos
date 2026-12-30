// Only the input thread owns this queue. Keep console calls in event order.
// A D-Bus success alone says nothing about free Virtio descriptors.
typedef struct {
    enum action_kind kind;
    int x, y;
    gint64 since;
} InputAction;

enum { INPUT_LIMIT = 512, INPUT_KEY_RESERVE = 32 };
static struct {
    InputAction pending[INPUT_LIMIT];
    unsigned head, count, keys, credit[2];
    uint8_t asking;
    gint64 requested, again, expires[2];
    int overflow, unavailable;
} delivery;

static void clear_keys(GDBusConnection *peer);

// Pipeline movement within one confirmed group on the same ordered
// connection. Collect every reply before the next edge, room check or
// ownership change. This context belongs solely to the input thread.
#include <glib-unix.h>
static GMainContext *movement;
static unsigned moving;

static gboolean wake_for_x(int fd, GIOCondition condition, gpointer unused) {
    return G_SOURCE_CONTINUE;
}

static void moved(GObject *object, GAsyncResult *result, gpointer unused) {
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) reply = g_dbus_connection_call_finish(G_DBUS_CONNECTION(object), result, &error);
    if (!reply && !input_stopping) fail(error->message);
    --moving;
}

static void send_move(GDBusConnection *peer, const char *method, GVariant *args) {
    ++moving;
    g_dbus_connection_call(peer, NULL, MOUSE_CONSOLE, MOUSE_INTERFACE, method, args,
                           G_VARIANT_TYPE_UNIT, G_DBUS_CALL_FLAGS_NONE, 1000, NULL, moved, NULL);
}

static void finish_motion(void) {
    while (moving) g_main_context_iteration(movement, TRUE);
}

static InputAction *pending_at(unsigned index) {
    return &delivery.pending[(delivery.head + index) % INPUT_LIMIT];
}

static void enqueue(enum action_kind kind, int x, int y) {
    if (delivery.count >= INPUT_LIMIT) {
        delivery.overflow = 1;
        return;
    }
    *pending_at(delivery.count++) = (InputAction){kind, x, y, g_get_monotonic_time()};
    if (kind == KEY_CHANGE) ++delivery.keys;
}

// Private host deadlines, measured from issue. A late reply must
// never restart a grab or extend it past the previous deadline.
enum { CAPTURE_RENEW_US = 100000, CAPTURE_LIMIT_US = 300000 };

static int ask_capture(uint8_t kind) {
    if (delivery.asking || moving || input_stopping || window_fd < 0) return 0;
    delivery.requested = g_get_monotonic_time();
    if (send(window_fd, &kind, 1, MSG_NOSIGNAL | MSG_DONTWAIT) != 1) return 0;
    delivery.asking = kind;
    if (!pointer.captured) pointer.expiry = delivery.requested + CAPTURE_LIMIT_US;
    return 1;
}

static void capture_result(GDBusConnection *peer, uint8_t kind, int refused) {
    if (pointer.lease == FREE_MOUSE) return; // cancelled locally
    gint64 now = g_get_monotonic_time();
    if (refused || now >= pointer.expiry || !accepting_input() || lost_output()) {
        leave_pointer(peer);
        return;
    }
    if (kind == CAPTURE_ARM && pointer.lease == ARMING) {
        pointer.lease = ARMED;
        pointer.expiry = 0; // holding F10 never confines the mouse
    } else if (kind == CAPTURE_CHECK && (pointer.lease == CONFIRMING || pointer.lease == GRABBED)) {
        pointer.renew = delivery.requested + CAPTURE_RENEW_US;
        pointer.expiry = delivery.requested + CAPTURE_LIMIT_US;
        if (pointer.lease == CONFIRMING) acquire_pointer(peer);
    } else {
        leave_pointer(peer);
    }
}

static void receive_reply(GDBusConnection *peer, int discard) {
    uint8_t response;
    int ready = wait_window(discard ? 6500 : 0);
    if (!discard && !ready && g_get_monotonic_time()-delivery.requested < 6500000) return;
    if (ready != 1 || recv(window_fd, &response, 1, 0) != 1 ||
        (response & 15) != delivery.asking || (response >> 4) > 2) {
        release_local();
        if (!input_stopping && !lost_output()) fail("guest input reply is unknown");
        return;
    }
    uint8_t kind = delivery.asking;
    delivery.asking = 0;
    if (discard) return;
    if (kind == CAPTURE_ARM || kind == CAPTURE_CHECK) {
        capture_result(peer, kind, response >> 4);
        return;
    }
    int point = kind == ROOM_POINT;
    if ((response >> 4) == 2 && point) {
        // No owner can account for this work (including at the F12
        // prompt). Never save it for a replacement. Preserve typing.
        delivery.credit[1] = 0;
        delivery.unavailable = 1;
        return;
    }
    gint64 now = g_get_monotonic_time();
    if (response >> 4) {
        // A busy or absent device cannot grant capacity. Give the
        // ordinary reader another turn, without spinning on the link.
        delivery.again = now + ((response >> 4) == 2 ? 5000 : 1000);
        return;
    }
    // Match WINDOW_KEYS and WINDOW_POINTS. Each action costs at most
    // two descriptors on the keyboard or three on the pointer.
    delivery.credit[point] = point ? 12 : 6;
    delivery.expires[point] = now + 100000;
}

static void interrupt_delivery(uint8_t *kind) {
    finish_motion();
    if (delivery.asking) receive_reply(NULL, 1);
    delivery.again = 0;
    delivery.credit[1] = 0;
    delivery.unavailable = 0;
    if (*kind == HOST_LEAVE) {
        unsigned kept = 0;
        for (unsigned i=0; i<delivery.count; ++i) {
            InputAction action = *pending_at(i);
            if (action.kind == KEY_CHANGE) *pending_at(kept++) = action;
        }
        delivery.count = kept;
    } else {
        if (*kind == HOST_BLUR) {
            for (unsigned i=0; i<delivery.count; ++i) {
                InputAction *a = pending_at(i);
                if (a->kind != KEY_CHANGE || !a->y) continue;
                switch (a->x) {
                case 29: case 0x9d: case 42: case 54: case 56: case 0xb8: case 58:
                    break; // Ctrl, Shift, Alt or Caps Lock alone
                default: *kind = HOST_UNSENT;
                }
            }
            if (delivery.overflow) *kind = HOST_UNSENT;
        }
        delivery = (typeof(delivery)){0};
    }
}

static int deliver_one(GDBusConnection *peer) {
    InputAction a = *pending_at(0);
    int point = a.kind != KEY_CHANGE;
    if (point && delivery.asking == CAPTURE_CHECK) return 0;
    if (moving && (a.kind == KEY_CHANGE || a.kind == BUTTON_CHANGE ||
                   !delivery.credit[1] || g_get_monotonic_time() >= delivery.expires[1])) return 0;
    // Releasing a forwarded button can spend that button's cleanup
    // reservation. No subsequent press can use it without fresh room.
    int release = a.kind == BUTTON_CHANGE && !a.y && (sent_buttons & (1u << a.x));
    gint64 now = g_get_monotonic_time();
    if (delivery.overflow || delivery.keys > INPUT_KEY_RESERVE || (!point && now-a.since >= 250000)) {
        clear_keys(peer);
        return 1;
    }
    // Leave time to deliver independent typing after cancelling a slow
    // pointer. The keyboard has its own deadline and reserved slots.
    if (point && (delivery.unavailable || delivery.count >= INPUT_LIMIT-INPUT_KEY_RESERVE ||
                  (!release && now-a.since >= 200000))) {
        if (test_input && delivery.count >= INPUT_LIMIT-INPUT_KEY_RESERVE) puts("BACKLOG");
        if (test_input) fprintf(stderr,"test cancelling %u reports, oldest %lld us\n",
                                delivery.count,(long long)(now-a.since));
        leave_pointer(peer);
        return 1;
    }
    if (!release && window_fd >= 0 && (!delivery.credit[point] || now >= delivery.expires[point])) {
        if (!delivery.asking && now >= delivery.again) {
            delivery.asking = point ? ROOM_POINT : ROOM_KEYS;
            delivery.requested = now;
            if (send(window_fd, &delivery.asking, 1, MSG_NOSIGNAL) != 1 && !input_stopping)
                fail("guest input capacity check failed");
        }
        return 0;
    }
    if (release) delivery.credit[1] = 0;
    else if (window_fd >= 0) --delivery.credit[point];
    switch (a.kind) {
    case KEY_CHANGE:
        key_edge(peer, a.x, a.y);
        sent_keys[a.x] = a.y;
        // Either recovery key may change the active input owner.
        if (a.x == 87 || a.x == 88) delivery.credit[0] = delivery.credit[1] = 0;
        --delivery.keys;
        break;
    case BUTTON_CHANGE:
        mouse_send(peer, a.y ? "Press" : "Release", g_variant_new("(u)", (unsigned)a.x));
        if (a.y) sent_buttons |= 1u<<a.x;
        else sent_buttons &= ~(1u<<a.x);
        break;
    case RELATIVE_MOVE: send_move(peer, "RelMotion", g_variant_new("(ii)", a.x, a.y)); break;
    case ABSOLUTE_MOVE:
        send_move(peer, "SetAbsPosition", g_variant_new("(uu)", (unsigned)a.x, (unsigned)a.y));
        break;
    }
    delivery.head = (delivery.head+1) % INPUT_LIMIT;
    --delivery.count;
    return 1;
}

static int capture_wait(GDBusConnection *peer) {
    gint64 now = g_get_monotonic_time();
    if (pointer.expiry && now >= pointer.expiry) {
        leave_pointer(peer);
    } else if (pointer.lease == ARMED && !pointer.toggle) {
        if (ask_capture(CAPTURE_CHECK)) pointer.lease = CONFIRMING;
        else release_local();
    } else if (pointer.captured && now >= pointer.renew && !delivery.asking && !moving) {
        if (!ask_capture(CAPTURE_CHECK)) leave_pointer(peer);
    }
    if (!pointer.expiry) return -1;
    gint64 due = pointer.captured && !delivery.asking ? pointer.renew : pointer.expiry;
    return (int)MAX(0, (due - now + 999) / 1000);
}

static xcb_generic_event_t *next_input(GDBusConnection *peer) {
    while (!input_stopping) {
        if (!output_stopped && lost_output()) return NULL;
        if (delivery.asking && !output_stopped) receive_reply(peer, 0);
        if (!output_stopped && lost_output()) return NULL;
        int timeout = relative && !output_stopped ? capture_wait(peer) : -1;
        if (!delivery.count && !moving) {
            if (output_stopped && stop_reason()) return NULL;
            int watch = output_stopped ? stop_fd : output_fd;
            if (session_stopped || (watch < 0 && !delivery.asking && timeout < 0))
                return xcb_wait_for_event(display);
            xcb_generic_event_t *event = xcb_poll_for_event(display);
            if (event || xcb_connection_has_error(display)) return event;
            struct pollfd idle[] = {{.fd=xcb_get_file_descriptor(display), .events=POLLIN},
                                    {.fd=watch, .events=POLLIN},
                                    {.fd=window_fd, .events=POLLIN}};
            if (delivery.asking && timeout < 0) timeout = 6500;
            if (poll(idle, delivery.asking ? 3 : 2, timeout) < 0 && errno != EINTR)
                fail("input window disconnected");
            continue;
        }
        if (lost_output()) return NULL;
        int progress = delivery.count && deliver_one(peer);
        xcb_generic_event_t *ev = xcb_poll_for_event(display);
        if (ev || xcb_connection_has_error(display)) return ev;
        if (progress) continue;
        if (moving && !pointer.captured) {
            g_main_context_iteration(movement, TRUE);
            continue;
        }
        if (moving && g_main_context_iteration(movement, FALSE)) continue;
        // Do not block F9 or focus changes while the VM has no room.
        struct pollfd fds[] = {{.fd=xcb_get_file_descriptor(display), .events=POLLIN},
                               {.fd=window_fd, .events=POLLIN}};
        if (poll(fds, delivery.asking ? 2 : 1, delivery.asking ? 10 : 1) < 0 && errno != EINTR)
            fail("input window disconnected");
    }
    return NULL;
}
