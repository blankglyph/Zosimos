// Linux X11 input for the paired interactive window. The guest owns the
// layout, shortcut selection and repeat clock. Never grab the host keyboard.
#include <stdatomic.h>
#include <xcb/xkb.h>
#include <xkbcommon/xkbcommon-x11.h>

static xcb_atom_t wm_protocols, wm_delete, input_notice;
static GThread *input_thread;
static _Atomic int input_stopping, visible, redraw_queued;
static _Atomic unsigned enable_from, completed;
static int test_input;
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
    [56]="LALT","SPCE","CAPS", [88]="FK12",
    [0x9c]="KPEN", [0x9d]="RCTL", [0xb8]="RALT", [0xc7]="HOME", [0xc8]="UP",
    [0xcb]="LEFT", [0xcd]="RGHT", [0xcf]="END", [0xd0]="DOWN", [0xd3]="DELE"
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
        if (key == XKB_KEYCODE_INVALID && i >= 0x80) continue;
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
    xcb_send_event(display, 0, window, 0, (const char *)&ev);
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

static void clear_keys(GDBusConnection *peer) {
    for (unsigned i = 8; i < 256; ++i) {
        if (keyboard.held[i] == 1) key_edge(peer, keyboard.code[i], 0);
        keyboard.held[i] = 0;
    }
}

static void handle_key(GDBusConnection *peer, uint8_t key, int down) {
    if (!keyboard.code[key]) return;
    if (!down) {
        if (keyboard.held[key] == 1) key_edge(peer, keyboard.code[key], 0);
        keyboard.held[key] = 0;
    } else if (!keyboard.held[key]) {
        if (keyboard.armed && visible && enable_from && keyboard.focus && !keyboard.waiting_map) {
            keyboard.held[key] = 1;
            key_edge(peer, keyboard.code[key], 1);
        } else {
            keyboard.held[key] = 2; // Suppress until a real release.
        }
    }
}

static void *input_loop(void *data) {
    GDBusConnection *peer = data;
    while (!input_stopping) {
        xcb_generic_event_t *ev = xcb_wait_for_event(display);
        if (!ev) fail("lost X11 event connection");
        unsigned type = ev->response_type & 127;
        if (input_stopping) { free(ev); break; }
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
                        keyboard.armed = 1;
                        if (test_input) puts("ARMED");
                    }
                }
            }
        } else if (type == XCB_KEY_PRESS || type == XCB_KEY_RELEASE) {
            xcb_key_press_event_t *key = (void *)ev;
            if (key->event == window && (test_input == !!(ev->response_type & 128)))
                handle_key(peer, key->detail, type == XCB_KEY_PRESS);
        } else if (!(ev->response_type & 128)) {
            switch (type) {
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
    return NULL;
}
