// Headless presenter regression. Supply X events, a clock and replies at the
// I/O boundary. Check the ordered acknowledgements and console edges.
// Build from the root with the paired presenter development packages.
// cc -std=gnu11 tools/test_present_input.c -o test-present-input $(pkg-config --cflags --libs gio-unix-2.0 xcb xcb-icccm xkbcommon-x11 xcb-xkb cairo)
// Run all cases or pass one name, e.g. repeat-expired.
#define _GNU_SOURCE
#include <cairo.h>
#include <gio/gio.h>
#include <glib-unix.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <xcb/xcb_icccm.h>

enum { LINK = 11, DISPLAY_LOST = 12 };
static const char *scenario;
static GString *trace, *typed;
static int shift;
static gint64 clock_us;
static uint8_t request;
static unsigned polls;

static _Noreturn void fail(const char *why) {
    fprintf(stderr, "FAIL %s: %s (trace [%s])\n", scenario, why, trace->str);
    exit(1);
}

static void expect(const char *step, const char *wanted) {
    if (strcmp(trace->str, wanted)) {
        fprintf(stderr, "FAIL %s / %s: expected [%s], got [%s]\n", scenario, step, wanted, trace->str);
        exit(1);
    }
    g_string_truncate(trace, 0);
}

// A request has one matching reply ready. Only arm DISPLAY_LOST on failure.
static int ready(struct pollfd *fds, nfds_t count, int timeout) {
    if (++polls > 64) fail("input pump stalled");
    for (nfds_t i=0; i<count; ++i) {
        if (fds[i].fd == DISPLAY_LOST || (fds[i].fd == LINK && request)) {
            fds[i].revents = POLLIN;
            return 1;
        }
    }
    fail("wait with no scripted reply");
}

static int ask(const void *byte) {
    if (request) fail("second request before reply");
    request = *(const uint8_t *)byte;
    return 1;
}

static int answer(void *byte) {
    // Grant one group or acknowledge a cancellation/reset with its exact byte.
    if (!request) fail("reply without request");
    g_string_append_printf(trace, " ack%u", request);
    *(uint8_t *)byte = request;
    request = 0;
    return 1;
}

static GVariant *console(const char *interface, const char *method, GVariant *args) {
    if (request) fail("console edge before acknowledgement");
    if (strcmp(interface, "org.qemu.Display1.Keyboard")) fail("unexpected pointer edge");
    if (strcmp(method, "Press") && strcmp(method, "Release")) fail(method);
    unsigned xt;
    g_variant_get(args, "(u)", &xt);
    g_variant_unref(args);
    int pressed = *method == 'P';
    g_string_append_printf(trace, " %c%u", pressed ? '+' : '-', xt);
    // Project only the console edges used by the focus cases onto a US
    // draft. A newline records a forwarded Enter press. The guest still
    // decides whether the command can run.
    if (xt == 42) shift = pressed;
    else if (pressed && xt == 30) g_string_append_c(typed, shift ? 'A' : 'a');
    else if (pressed && xt == 48) g_string_append_c(typed, shift ? 'B' : 'b');
    else if (pressed && xt == 28) g_string_append_c(typed, '\n');
    return g_variant_ref_sink(g_variant_new("()"));
}

enum { W = 1920, H = 1080 };
static xcb_generic_event_t *take_event(int wait);
static long long now(void) { return clock_us; }
static gboolean redraw(void *unused) { return G_SOURCE_REMOVE; }

#define g_get_monotonic_time() clock_us
#define g_dbus_connection_call_sync(c,b,p,i,m,a,...) console(i,m,a)
#define g_dbus_connection_call(...) fail("unexpected movement")
#define send(fd,data,...) ask(data)
#define recv(fd,data,...) answer(data)
#define poll ready
#define xcb_get_file_descriptor(...) (-1)
#define g_unix_fd_source_new(...) g_idle_source_new()
#define xcb_wait_for_event(...) take_event(1)
#define xcb_poll_for_event(...) take_event(0)
#define xcb_connection_has_error(...) 0
#define xcb_icccm_set_wm_name(d,w,t,f,n,s) ((void)(s))
#define xcb_flush(...) ((void)0)
#define xcb_change_property(...) ((void)0)
#define xcb_ungrab_pointer(...) g_string_append(trace, " free")
// Force a Cairo error surface. Input must stop even if the warning cannot draw.
#define cairo_image_surface_create(...) cairo_image_surface_create(CAIRO_FORMAT_INVALID, 0, 0)
#define HOST_GTK
#define HOST_INTERACTIVE
#include "present_window.h"

enum { ENTER = 36, A = 38, SHIFT = 50, B = 56, F11 = 95, F12 = 96, RCTRL = 105 };
static xcb_generic_event_t *event;

static xcb_generic_event_t *take_event(int wait) {
    xcb_generic_event_t *next = event;
    event = NULL;
    if (wait && !next) input_stopping = 1;
    return next;
}

// Pump the actual loop until it would block on the next X event.
static void pump(void) {
    polls = 0;
    input_loop(NULL);
    input_stopping = 0;
    if (event || delivery.count || request) fail("unfinished event or delivery");
}

static void message(xcb_atom_t type, unsigned value) {
    event = calloc(1, sizeof *event);
    xcb_client_message_event_t *msg = (void *)event;
    *msg = (xcb_client_message_event_t){.response_type=XCB_CLIENT_MESSAGE, .window=window,
        .format=32, .type=type, .data.data32={value}};
    pump();
}

static void edge(int key, int down) {
    event = calloc(1, sizeof *event);
    xcb_key_press_event_t *e = (void *)event;
    e->response_type = down ? XCB_KEY_PRESS : XCB_KEY_RELEASE;
    e->event = window;
    e->detail = key;
    pump();
}

static void down(int key) { edge(key, 1); }
static void up(int key) { edge(key, 0); }

// Ack bytes 1 leave, 2 blur, 3 reset, 4 keyboard room, 66 blur with unsent typing.
static void check_repress(int key, const char *expected) {
    down(key);
    expect("host repeat before physical release", "");
    up(key);
    expect("physical release after cancellation", "");
    down(key);
    down(key);
    up(key);
    expect("fresh press, repeat and release", expected);
}

static void uninterrupted(void) {
    down(SHIFT); down(A); down(A); up(A); up(SHIFT);
    expect("one shifted letter", " ack4 +42 +30 -30 -42");
    down(ENTER); down(ENTER); up(ENTER);
    expect("one Return", " +28 -28");
}

static void expired(void) {
    handle_key(NULL, ENTER, 1);
    if (deliver_one(NULL) || request != ROOM_KEYS) fail("expected pending keyboard probe");
    clock_us += 250000;
    pump();
    expect("expired press must report HOST_UNSENT", " ack4 ack66");
    check_repress(ENTER, " ack3 ack4 +28 -28");
}

static void overflow(void) {
    handle_key(NULL, ENTER, 1);
    for (int i=0; i<16; ++i) {
        handle_key(NULL, A, 1);
        handle_key(NULL, A, 0);
    }
    pump();
    expect("33 key actions must report HOST_UNSENT", " ack66");
    check_repress(ENTER, " ack3 ack4 +28 -28");
}

static void full_queue(void) {
    for (int i=0; i<INPUT_LIMIT; ++i) enqueue(ABSOLUTE_MOVE, 100, 200);
    handle_key(NULL, ENTER, 1); // did not even fit in the ring
    pump();
    expect("dropped Enter must report HOST_UNSENT", " ack66");
    check_repress(ENTER, " ack3 ack4 +28 -28");
}

static void close_held(void) {
    down(ENTER);
    message(wm_protocols, wm_delete);
    expect("acknowledge close before virtual up", " ack4 +28 ack2 -28");
    check_repress(ENTER, " ack3 ack4 +28 -28");
}

static void cleanup(void) {
    down(SHIFT);
    handle_key(NULL, SHIFT, 0); // physically up, release not yet forwarded
    handle_key(NULL, ENTER, 1); // physically down, never forwarded
    clear_keys(NULL);
    expect("release only forwarded Shift, report pending Enter", " ack4 +42 ack66 -42");
    down(SHIFT); up(SHIFT);
    expect("already released Shift must work immediately", " ack3 ack4 +42 -42");
    check_repress(ENTER, " +28 -28");
}

static void release_only(void) {
    down(ENTER);
    handle_key(NULL, ENTER, 0);
    clear_keys(NULL);
    expect("queued up needs cleanup, no loss warning", " ack4 +28 ack2 -28");
    down(ENTER); up(ENTER);
    expect("first deliberate Return", " ack3 ack4 +28 -28");
}

static void recovery(void) {
    handle_key(NULL, RCTRL, 1);
    clear_keys(NULL);
    expect("unsent modifier alone needs no loss warning", " ack2");
    clear_keys(NULL); // repeated cancellation must keep an already suppressed hold
    check_repress(RCTRL, " ack3 ack4 +157 -157");
    down(F11); clear_keys(NULL);
    expect("F11 cleanup", " +87 ack2 -87");
    check_repress(F11, " ack3 ack4 +87 ack4 -87");
    down(F12); clear_keys(NULL);
    expect("F12 cleanup", " ack4 +88 ack2 -88");
    check_repress(F12, " ack3 ack4 +88 ack4 -88");
}

static void focus(int in) {
    event = calloc(1, sizeof *event);
    xcb_focus_in_event_t *f = (void *)event;
    f->response_type = in ? XCB_FOCUS_IN : XCB_FOCUS_OUT;
    f->event = window;
    f->detail = XCB_NOTIFY_DETAIL_NONLINEAR;
    pump();
    if (accepting_input()) fail("accepted input outside focus or before keymap");
}

// The window may never see a physical up while inactive. Supply only
// the new X keymap (keycodes 8..255), with zero or one key still down.
static void return_with(int held) {
    focus(1);
    event = calloc(1, sizeof *event);
    xcb_keymap_notify_event_t *map = (void *)event;
    map->response_type = XCB_KEYMAP_NOTIFY;
    if (held) map->keys[(held-8)/8] = 1u << (held%8);
    pump();
    if (!accepting_input()) fail("missing input after focus keymap");
}

static void expect_text(const char *wanted) {
    if (strcmp(typed->str, wanted)) {
        fprintf(stderr, "FAIL %s: expected text [%s], got [%s]\n", scenario, wanted, typed->str);
        exit(1);
    }
}

static void focus_twice(void) {
    down(SHIFT); down(A);
    expect("draft before loss", " ack4 +42 +30");
    expect_text("A");
    focus(0);
    expect("blur then virtual releases", " ack2 -30 -42");
    return_with(A); // Shift released while away
    if (keyboard.held[SHIFT]) fail("missing Shift release on first return");
    down(A); // host repeat
    focus(0);
    return_with(0); // A released on the second trip away
    expect("neither return sends input", "");
    expect_text("A");
    down(A); down(A); up(A);
    expect("first unshifted press", " ack3 ack4 +30 -30");
    expect_text("Aa");
    down(SHIFT); down(B); up(B); up(SHIFT);
    down(B); up(B);
    expect("new Shift and ordinary typing", " +42 +48 -48 -42 ack4 +48 -48");
    expect_text("AaBb");
}

static void focus_held_enter(void) {
    down(ENTER); // already forwarded, only its up is outstanding
    focus(0);
    expect("one Enter and its cleanup", " ack4 +28 ack2 -28");
    return_with(ENTER);
    down(ENTER);
    focus(0);
    return_with(ENTER);
    expect("held Return across two visits", "");
    expect_text("\n");
    check_repress(ENTER, " ack3 ack4 +28 -28");
    expect_text("\n\n");
}

static void focus_pending_enter(void) {
    down(A); up(A); down(B); up(B); down(A); up(A);
    expect("use one complete group", " ack4 +30 -30 +48 -48 +30 -30");
    expect_text("aba");
    // The real loop polls for X events while waiting for new credit.
    // A queued FocusOut must beat the reply, without advancing the clock.
    handle_key(NULL, ENTER, 1);
    focus(0);
    expect("discard room then report unsent Enter", " ack4 ack66");
    return_with(ENTER);
    down(ENTER);
    focus(0);
    return_with(B); // Return released, B pressed elsewhere
    down(B); up(B);
    expect("no replay or inherited B", "");
    expect_text("aba");
    down(ENTER); down(ENTER); up(ENTER);
    expect("first deliberate Return", " ack3 ack4 +28 -28");
    expect_text("aba\n");
    down(B); up(B);
    expect("typing continues", " +48 -48");
    expect_text("aba\nb");
}

static void pointer_leave(void) {
    down(SHIFT);
    enqueue(ABSOLUTE_MOVE, 100, 200);
    handle_key(NULL, A, 1);
    handle_key(NULL, A, 0);
    leave_pointer(NULL);
    pump();
    down(SHIFT); up(SHIFT);
    expect("pointer exit preserves typing and held Shift", " ack4 +42 ack1 +30 -30 -42");
}

static void capture_expired(void) {
    // A renewal cannot extend the old grant if it arrives at expiry.
    // Release the host before draining even a pending keyboard probe.
    relative = pointer.captured = 1;
    pointer.lease = GRABBED;
    pointer.expiry = clock_us + CAPTURE_LIMIT_US;
    pointer.renew = clock_us + CAPTURE_RENEW_US;
    clock_us = pointer.renew;
    capture_wait(NULL);
    if (request != CAPTURE_CHECK || !pointer.captured) fail("missing renewal");
    clock_us = pointer.expiry;
    receive_reply(NULL, 0);
    expect("late grant", " ack7 free ack1");
    if (pointer.captured || pointer.lease != FREE_MOUSE) fail("late renewal");
    pointer.captured = pointer.active = 1;
    pointer.lease = GRABBED;
    pointer.expiry = clock_us;
    delivery.asking = request = ROOM_KEYS;
    capture_wait(NULL);
    expect("expiry before draining keyboard", " free ack4 ack1");
    if (pointer.captured || delivery.asking) fail("timeout did not release");
    relative = 0;
}

static void capture_cancelled(void) {
    relative = 1;
    pointer.active = 0;
    pointer.clean = 1;
    keyboard.code[76] = 68; // F10
    keyboard.code[75] = 67; // F9
    handle_key(NULL, 76, 1);
    handle_key(NULL, 76, 0);
    if (request != CAPTURE_ARM || pointer.captured) fail("press armed without reply");
    receive_reply(NULL, 0);
    capture_wait(NULL);
    if (request != CAPTURE_CHECK || pointer.captured) fail("release skipped check");
    handle_key(NULL, 75, 1);
    handle_key(NULL, 75, 0);
    receive_reply(NULL, 0);
    if (pointer.captured || pointer.lease != FREE_MOUSE) fail("F9 lost to stale reply");
    expect("F9 during confirmation", " ack6 ack7");
    relative = 0;
}

static void capture_f9(void) {
    // The clock stays fixed. Only the key can end this grab.
    relative = pointer.captured = 1;
    pointer.lease = GRABBED;
    pointer.expiry = clock_us + CAPTURE_LIMIT_US;
    pointer.renew = clock_us + CAPTURE_RENEW_US;
    delivery.asking = request = ROOM_POINT;
    keyboard.code[75] = 67;
    handle_key(NULL, 75, 1);
    expect("F9 releases before the pointer reply", " free ack5 ack1");
    if (pointer.captured || pointer.lease != FREE_MOUSE || delivery.asking || delivery.credit[1])
        fail("F9 left capture or a pointer grant active");
    handle_key(NULL, 75, 0);
    relative = 0;
}

static void display_loss(void) {
    handle_key(NULL, ENTER, 1);
    output_fd = DISPLAY_LOST;
    pump();
    output_fd = -1;
    message(input_notice, 1);
    down(ENTER); up(ENTER); down(A); up(A);
    expect("pending and fresh input after display loss", "");
    if (!output_stopped || keyboard.armed) fail("display loss must prevent rearming");
}

int main(int argc, char **argv) {
    static const struct { const char *name; void (*run)(void); } cases[] = {
        {"uninterrupted", uninterrupted}, {"repeat-expired", expired}, {"repeat-overflow", overflow},
        {"repeat-close", close_held}, {"full-queue", full_queue}, {"cleanup", cleanup},
        {"release-only", release_only}, {"recovery", recovery},
        {"focus-twice", focus_twice}, {"focus-held-enter", focus_held_enter},
        {"focus-pending-enter", focus_pending_enter},
        {"pointer-leave", pointer_leave}, {"display-loss", display_loss},
        {"capture-expired", capture_expired}, {"capture-cancelled", capture_cancelled},
        {"capture-f9", capture_f9},
    };
    if (argc > 2) {
        fprintf(stderr, "usage: %s [case]\n", argv[0]);
        return 2;
    }
    input_thread = g_thread_self();
    trace = g_string_new(NULL);
    typed = g_string_new(NULL);
    for (unsigned i=0; i<G_N_ELEMENTS(cases); ++i) {
        if (argc == 2 && strcmp(argv[1], cases[i].name)) continue;
        scenario = cases[i].name;
        g_string_truncate(typed, 0);
        shift = 0;
        keyboard = (Keyboard){.focus=1, .armed=1,
            .code={[ENTER]=28,[A]=30,[SHIFT]=42,[B]=48,[F11]=87,[F12]=88,[RCTRL]=0x9d}};
        delivery = (typeof(delivery)){0};
        memset(sent_keys, 0, sizeof sent_keys);
        output_stopped = 0;
        pointer.active = window_live = visible = enable_from = completed = 1;
        window_fd = LINK;
        window = 7; wm_protocols = 8; wm_delete = 9; input_notice = 10;
        clock_us = 100;
        cases[i].run();
        printf("PASS %s\n", scenario);
    }
    g_string_free(typed, TRUE);
    g_string_free(trace, TRUE);
    if (!scenario) fprintf(stderr, "unknown presenter case: %s\n", argv[1]);
    return scenario ? 0 : 2;
}
