// Linux X11 input for the paired interactive window. The guest owns the
// layout, shortcut selection and repeat clock. Never grab the host keyboard.
#include <stdatomic.h>
#include <xcb/xkb.h>
#include <xkbcommon/xkbcommon-x11.h>

static xcb_atom_t wm_protocols, wm_delete, input_notice;
static GThread *input_thread;
static _Atomic int input_stopping, visible, redraw_queued;
static _Atomic unsigned enable_from, completed;
static int test_input, relative;
static int window_fd = -1, window_live;
static int output_fd = -1, stop_fd = -1;
static _Atomic int session_stopped;
enum { CLOSE_INTERRUPTED = 42 }; // interactive.run checks the independent watch too.
static _Atomic int output_stopped;
enum { HOST_LEAVE = 1, HOST_BLUR, HOST_RESET, ROOM_KEYS, ROOM_POINT,
       CAPTURE_ARM, CAPTURE_CHECK, HOST_UNSENT = 0x42 };
static gboolean redraw(void *unused);

typedef struct {
    uint8_t code[256], held[256];
    int focus, waiting_map, armed;
} Keyboard;

static Keyboard keyboard;

// Physical XKB names in XT order. The high bit encodes an E0 prefix on
// QEMU's private Display1.Keyboard interface. Unsupported keys stay local.
static const char *const physical[256] = {
    [1]="ESC", "AE01","AE02","AE03","AE04","AE05","AE06","AE07","AE08","AE09","AE10","AE11","AE12",
    "BKSP","TAB","AD01","AD02","AD03","AD04","AD05","AD06","AD07","AD08","AD09","AD10","AD11","AD12",
    "RTRN","LCTL","AC01","AC02","AC03","AC04","AC05","AC06","AC07","AC08","AC09","AC10","AC11",
    "TLDE","LFSH","BKSL","AB01","AB02","AB03","AB04","AB05","AB06","AB07","AB08","AB09","AB10","RTSH",
    [56]="LALT","SPCE","CAPS", [59]="FK01","FK02","FK03","FK04","FK05","FK06","FK07","FK08","FK09","FK10", [87]="FK11","FK12",
    [0x9c]="KPEN", [0x9d]="RCTL", [0xb8]="RALT", [0xc7]="HOME", [0xc8]="UP", [0xc9]="PGUP",
    [0xcb]="LEFT", [0xcd]="RGHT", [0xcf]="END", [0xd0]="DOWN", [0xd1]="PGDN", [0xd3]="DELE"
};

static void load_keys(void) {
    if (!xkb_x11_setup_xkb_extension(display, 1, 0, XKB_X11_SETUP_XKB_EXTENSION_NO_FLAGS,
                                     NULL, NULL, NULL, NULL)) fail("XKB unavailable");
    unsigned flag = XCB_XKB_PER_CLIENT_FLAG_DETECTABLE_AUTO_REPEAT;
    xcb_xkb_per_client_flags_reply_t *flags = xcb_xkb_per_client_flags_reply(display,
        xcb_xkb_per_client_flags(display, XCB_XKB_ID_USE_CORE_KBD, flag, flag, 0, 0, 0), NULL);
    if (!flags || !(flags->value & flag)) fail("need detectable X11 repeat");
    free(flags);
    struct xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!context) fail("XKB context");
    int32_t id = xkb_x11_get_core_keyboard_device_id(display);
    struct xkb_keymap *map = xkb_x11_keymap_new_from_device(context, display, id, XKB_KEYMAP_COMPILE_NO_FLAGS);
    if (!map) fail("XKB physical map");
    for (unsigned i = 1; i < G_N_ELEMENTS(physical); ++i) {
        if (!physical[i]) continue;
        xkb_keycode_t key = xkb_keymap_key_by_name(map, physical[i]);
        if (key == XKB_KEYCODE_INVALID && (i >= 0x80 || (i >= 59 && i <= 66))) continue;
        if (key < 8 || key > 255 || keyboard.code[key]) fail("unsupported XKB physical map");
        keyboard.code[key] = i;
    }
    xkb_keymap_unref(map);
    xkb_context_unref(context);
    wm_protocols = atom("WM_PROTOCOLS");
    wm_delete = atom("WM_DELETE_WINDOW");
    input_notice = atom("_ZOSIMOS_DISPLAY_READY");
    xcb_icccm_set_wm_protocols(display, window, wm_protocols, 1, &wm_delete);
}

static void notice(unsigned serial) {
    xcb_client_message_event_t ev = {.response_type=XCB_CLIENT_MESSAGE, .format=32,
        .window=window, .type=input_notice, .data.data32={serial}};
    // Address the input connection even when GTK owns the window.
    xcb_send_event(display, 0, window, XCB_EVENT_MASK_EXPOSURE, (const char *)&ev);
    xcb_flush(display);
}

// An X event in the same stream as keyboard events prevents earlier
// queued presses from entering a newly visible session.
static void display_ready(unsigned serial) {
    unsigned floor = enable_from;
    if (floor && serial >= floor && completed < floor) {
        completed = serial;
        notice(serial);
    }
}

static void key_edge(GDBusConnection *peer, unsigned code, int down) {
    GError *error = NULL;
    g_autoptr(GVariant) ack = g_dbus_connection_call_sync(peer, NULL, "/org/qemu/Display1/Console_0",
        "org.qemu.Display1.Keyboard", down ? "Press" : "Release", g_variant_new("(u)", code),
        G_VARIANT_TYPE_UNIT, G_DBUS_CALL_FLAGS_NONE, 1000, NULL, &error);
    if (!ack && !input_stopping) fail(error->message);
}

enum action_kind { KEY_CHANGE, BUTTON_CHANGE, ABSOLUTE_MOVE, RELATIVE_MOVE };
static void enqueue(enum action_kind kind, int x, int y);
static void interrupt_delivery(uint8_t *kind);
static unsigned sent_buttons;
static uint8_t sent_keys[256];

// The launcher keeps a single byte readable across host reconnects.
// Never wait out a guest acknowledgement while the host needs its mouse.
static int lost_output(void) {
    if (output_stopped) return 1;
    struct pollfd watch = {.fd=output_fd, .events=POLLIN};
    return output_fd >= 0 && poll(&watch, 1, 0) > 0;
}

// Peek without consuming. A replacement window must see the same reason.
// Losing the launcher alone cannot establish a guest failure.
static int stop_reason(void) {
    if (stop_fd < 0 || session_stopped) return 0;
    uint8_t reason;
    ssize_t n;
    do n = recv(stop_fd, &reason, 1, MSG_PEEK | MSG_DONTWAIT); while (n < 0 && errno == EINTR);
    if (!n || (n < 0 && errno != EAGAIN)) stop_fd = -1;
    return n == 1 ? reason : 0;
}

static int wait_window(int timeout) {
    struct pollfd wait[] = {{.fd=window_fd, .events=POLLIN}, {.fd=output_fd, .events=POLLIN}};
    int n = poll(wait, 2, timeout);
    return wait[1].revents ? -1 : n;
}

static void host_change(uint8_t kind) {
    if (window_fd < 0 || input_stopping || lost_output()) return;
    interrupt_delivery(&kind);
    if (lost_output()) return;
    uint8_t reply;
    if (send(window_fd, &kind, 1, MSG_NOSIGNAL) != 1 ||
        wait_window(6500) != 1 || recv(window_fd, &reply, 1, 0) != 1 || reply != kind) {
        if (!input_stopping && !lost_output()) fail("guest did not acknowledge input cancellation");
    }
}

static void begin_input(void) {
    if (!window_live) host_change(HOST_RESET);
    window_live = 1;
}

static int accepting_input(void) {
    return keyboard.armed && visible && enable_from && keyboard.focus && !keyboard.waiting_map;
}

#include "present_pointer.h"
#include "present_delivery.h"
#include "present_warning.h"

static void clear_keys(GDBusConnection *peer) {
    release_local();
    if (window_live) host_change(HOST_BLUR);
    if (lost_output()) return;
    clear_buttons(peer);
    window_live = 0;
    unsigned releases = 0;
    for (unsigned i = 1; i < 256; ++i) {
        if (sent_keys[i]) {
            if (releases == 8) { host_change(HOST_BLUR); releases = 0; }
            key_edge(peer, i, 0);
            sent_keys[i] = 0;
            ++releases;
        }
    }
    // Releasing virtual XT keys doesn't release the physical X keys.
    // Suppress repeats until key-up or the next focus keymap snapshot.
    for (unsigned key = 8; key < G_N_ELEMENTS(keyboard.held); ++key)
        if (keyboard.held[key]) keyboard.held[key] = 2;
}

static void handle_key(GDBusConnection *peer, uint8_t key, int down) {
    if (!keyboard.code[key]) return;
    if (keyboard.code[key] == 67 || keyboard.code[key] == 68) {
        if (relative) capture_key(peer, key, down);
        return;
    }
    // A recovery action must never finish a pending F10, even if its
    // press is still waiting for the guest to observe it.
    if (relative && !pointer.captured && down && (keyboard.code[key] == 87 || keyboard.code[key] == 88))
        release_local();
    if (!down) {
        if (keyboard.held[key] == 1) enqueue(KEY_CHANGE, keyboard.code[key], 0);
        keyboard.held[key] = 0;
    } else if (!keyboard.held[key]) {
        if (accepting_input()) {
            begin_input();
            keyboard.held[key] = 1;
            enqueue(KEY_CHANGE, keyboard.code[key], 1);
        } else {
            keyboard.held[key] = 2; // Suppress until a real release.
        }
    }
}

static void *input_loop(void *data) {
    GDBusConnection *peer = data;
#ifdef HOST_VULKAN
    int remapped = 0;
#endif
    movement = g_main_context_new();
    g_main_context_push_thread_default(movement);
    GSource *wake_x = g_unix_fd_source_new(xcb_get_file_descriptor(display), G_IO_IN);
    g_source_set_callback(wake_x, G_SOURCE_FUNC(wake_for_x), NULL, NULL);
    g_source_attach(wake_x, movement);
    while (!input_stopping) {
        xcb_generic_event_t *ev = next_input(peer);
        if (input_stopping) { free(ev); break; }
        int lost = !output_stopped && lost_output();
        int reason = (lost || output_stopped) ? stop_reason() : 0;
        if (reason || lost) {
            free(ev);
            stop_window_input(reason);
            continue;
        }
        if (!ev) fail("lost X11 event connection");
        unsigned type = ev->response_type & 127;
        if (session_stopped && type == XCB_CLIENT_MESSAGE) {
            xcb_client_message_event_t *msg = (void *)ev;
            if (msg->window == window && msg->format == 32 && msg->type == wm_protocols &&
                msg->data.data32[0] == wm_delete) _exit(CLOSE_INTERRUPTED);
        }
        if (output_stopped && type != XCB_EXPOSE && type != XCB_MAP_NOTIFY &&
            type != XCB_UNMAP_NOTIFY && type != XCB_DESTROY_NOTIFY) {
            free(ev);
            continue;
        }
        if (type == XCB_CLIENT_MESSAGE) {
            xcb_client_message_event_t *msg = (void *)ev;
            if (msg->window == window && msg->format == 32) {
                unsigned serial = msg->data.data32[0];
                if (msg->type == wm_protocols && serial == wm_delete) {
                    clear_keys(peer);
                    const char text[] = "Zosimos - type shutdown in the guest to exit safely";
                    xcb_icccm_set_wm_name(display, window, XCB_ATOM_STRING, 8, sizeof text-1, text);
                    xcb_flush(display);
                } else if (msg->type == input_notice) {
                    if (!serial) {
                        keyboard.armed = 0;
                        clear_keys(peer);
                    } else if (enable_from && serial >= enable_from && serial <= completed && visible) {
#ifdef HOST_VULKAN
                        // The X11 window can still be partly stale after the
                        // first reported present on return. Request the
                        // latest full frame again before admitting input.
                        if (remapped) {
                            remapped = 0;
                            enable_from = 0;
                            if (!atomic_exchange(&redraw_queued, 1)) g_idle_add(redraw, NULL);
                            free(ev);
                            continue;
                        }
#endif
                        keyboard.armed = 1;
                        if (test_input) puts("ARMED");
                    }
                }
            }
        } else if (type == XCB_KEY_PRESS || type == XCB_KEY_RELEASE) {
            xcb_key_press_event_t *key = (void *)ev;
            if (key->event == window && (test_input == !!(ev->response_type & 128)))
                handle_key(peer, key->detail, type == XCB_KEY_PRESS);
        } else if (type == XCB_BUTTON_PRESS || type == XCB_BUTTON_RELEASE || type == XCB_MOTION_NOTIFY) {
            xcb_button_press_event_t *point = (void *)ev;
            int synthetic = test_input && !(relative && type == XCB_MOTION_NOTIFY);
            if (point->event == window && window_fd >= 0 && (synthetic == !!(ev->response_type & 128)))
                handle_pointer(peer, type, point, ev->full_sequence);
        } else if (!(ev->response_type & 128)) {
            switch (type) {
            case XCB_LEAVE_NOTIFY:
                leave_pointer(peer);
                break;
            case XCB_FOCUS_IN:
                if (test_input) fprintf(stderr, "test window gained focus at %lld\n", now());
                clear_keys(peer);
                keyboard.waiting_map = 1;
                keyboard.focus = 1;
                break;
            case XCB_KEYMAP_NOTIFY:
                if (keyboard.waiting_map) {
                    // FocusIn is followed by a snapshot of keys already
                    // down. Never inherit a press or its host repeats.
                    xcb_keymap_notify_event_t *keys = (void *)ev;
                    for (unsigned i=8; i<256; ++i)
                        keyboard.held[i] = (keys->keys[i/8-1] & (1 << (i%8))) ? 2 : 0;
                    keyboard.waiting_map = 0;
                }
                break;
            case XCB_FOCUS_OUT:
            case XCB_UNMAP_NOTIFY:
                if (test_input) fprintf(stderr, "test window event %u (detail %u) at %lld\n", type,
                                        ((xcb_focus_out_event_t *)ev)->detail, now());
                keyboard.focus = keyboard.waiting_map = 0;
                clear_keys(peer);
                if (type == XCB_UNMAP_NOTIFY) {
#ifdef HOST_VULKAN
                    remapped = 1;
#endif
                    visible = 0;
                    keyboard.armed = 0;
                    enable_from = 0;
                }
                break;
            case XCB_MAP_NOTIFY:
                visible = 1;
                if (!atomic_exchange(&redraw_queued, 1)) g_idle_add(redraw, NULL);
                break;
            case XCB_EXPOSE:
                if (!((xcb_expose_event_t *)ev)->count && !atomic_exchange(&redraw_queued, 1))
                    g_idle_add(redraw, NULL);
                break;
            case XCB_DESTROY_NOTIFY: fail("window destroyed");
            default: check_window(ev);
            }
        }
        free(ev);
    }
    g_source_destroy(wake_x);
    g_source_unref(wake_x);
    finish_motion();
    g_main_context_pop_thread_default(movement);
    g_main_context_unref(movement);
    return NULL;
}
