// Optional Linux display for the paired, full-frame 2D workload only.
// A private QEMU D-Bus peer arrives on stdin. No connection to a session bus.
#define _GNU_SOURCE
#include <gio/gio.h>
#include <pixman.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

#include "cadence_digits.h"

enum { W = 1920, H = 1080, PITCH = W*4, BYTES = H*PITCH };

static _Noreturn void fail(const char *why) {
    fprintf(stderr, "presenter: %s\n", why);
    exit(1);
}

#ifdef HOST_INTERACTIVE
static int record_frames;
#else
enum { record_frames = 1 };
#endif
static FILE *records;
#define RECORD(...) do { if (record_frames) fprintf(records, __VA_ARGS__); } while (0)
#include "present_window.h"
#ifdef HOST_VULKAN
#include "present_vulkan.h"
#elif defined(HOST_GTK)
#include "present_gtk.h"
#else
#include "present_x11.h"
#endif

#ifdef HOST_INTERACTIVE
static const uint8_t *native_image;
static unsigned surface_width, surface_height;
#endif
static unsigned sequence;
static void snapshot(const uint8_t *data) {
    if (!++sequence || (record_frames && sequence > 131072)) fail("frame limit");
#ifdef HOST_INTERACTIVE
    if (native_image && !enable_from && visible) enable_from = sequence;
    if (!record_frames) {
        publish(sequence, data);
        return;
    }
#endif
    long long start = now();
    int first = number(data+460*PITCH+1034*4+2, PITCH);
    for (int i = 1; first > 0 && i < 7; ++i)
        if (number(data+(460+i*28)*PITCH+1034*4+2, PITCH) != first+i) first = -1;
    uint32_t cell = ink(data+488*PITCH+431*4+2, PITCH, 4);
    int key = cell == glyph[10] ? 0 : cell == glyph[11] ? 1 : -1;
    RECORD("F %u %lld %d %d\n", sequence, start, first > 0 ? first+6 : -1, key);
    publish(sequence, data);
}

#ifdef HOST_INTERACTIVE
static gboolean redraw(void *unused) {
    redraw_queued = 0;
    if (visible && sequence && native_image) {
#ifdef HOST_GTK
        snapshot(software_pixels);
#else
        snapshot(mapped+ready_slot*BYTES);
#endif
    }
    return G_SOURCE_REMOVE;
}

static void blank(void) {
    // Zero-initialized storage keeps an entire black frame out of each
    // executable. Only pass it on as read-only pixels.
    static uint8_t empty[BYTES];
    native_image = NULL;
    enable_from = 0;
    notice(0);
    snapshot(empty);
}
#endif

#define BASE "org.qemu.Display1"
#define LISTENER BASE ".Listener"
#define MAP LISTENER ".Unix.Map"
static const char interfaces[] =
    "<node><interface name='" LISTENER "'>"
    "<property name='Interfaces' type='as' access='read'/>"
    "<method name='Disable'/>"
    "</interface><interface name='" MAP "'>"
    "<method name='ScanoutMap'><arg type='h'/><arg type='u'/><arg type='u'/>"
    "<arg type='u'/><arg type='u'/><arg type='u'/></method>"
    "<method name='UpdateMap'><arg type='i'/><arg type='i'/><arg type='i'/><arg type='i'/></method>"
    "</interface></node>";

static GVariant *features(GDBusConnection *c, const char *sender, const char *path,
                          const char *iface, const char *name, GError **err, void *user) {
    return g_variant_new_strv((const char *[]){MAP}, 1);
}

// Paired resources alternate. Retain at most two file mappings, never
// pixels for later use. The mapping itself pins the inode until eviction.
static struct {
    dev_t device;
    ino_t inode;
    void *data;
} views[2];

static const uint8_t *scanout(int fd) {
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < BYTES)
        fail("invalid scanout file");
    static unsigned next;
    for (unsigned i = 0; i < G_N_ELEMENTS(views); i++) {
        if (views[i].data && views[i].device == st.st_dev && views[i].inode == st.st_ino)
            return views[i].data;
    }
    unsigned i = next;
    next ^= 1;
    if (views[i].data) munmap(views[i].data, BYTES);
    views[i].data = mmap(NULL, BYTES, PROT_READ, MAP_SHARED, fd, 0);
    if (views[i].data == MAP_FAILED) fail("cannot map scanout");
    views[i].device = st.st_dev;
    views[i].inode = st.st_ino;
    return views[i].data;
}

static void receive(GDBusConnection *c, const char *sender, const char *path, const char *iface,
                    const char *method, GVariant *args, GDBusMethodInvocation *call, void *user) {
    if (!strcmp(method, "ScanoutMap")) {
#ifdef HOST_VULKAN
        begin_feedback();
#endif
        int index;
        unsigned offset, w, h, pitch, format;
        g_variant_get(args, "(huuuuu)", &index, &offset, &w, &h, &pitch, &format);
        if (!sequence) fprintf(stderr, "scanout %ux%u %u %x offset %u\n", w,h,pitch,format,offset);
#ifdef HOST_INTERACTIVE
        surface_width = w;
        surface_height = h;
        // The Q35 firmware starts in a smaller mode. Drop the previous
        // image and park input until a native frame has been presented.
        if (w && h && w <= W && h <= H && (w != W || h != H)) {
            blank();
            g_dbus_method_invocation_return_value(call, NULL);
            return;
        }
#endif
        if (offset || w != W || h != H || pitch != PITCH ||
            (format != PIXMAN_x8r8g8b8 && format != PIXMAN_a8r8g8b8)) fail("unsupported scanout");
        GUnixFDList *files = g_dbus_message_get_unix_fd_list(g_dbus_method_invocation_get_message(call));
        if (!files || index != 0 || g_unix_fd_list_get_length(files) != 1) fail("missing scanout fd");
        int fd = g_unix_fd_list_get(files, index, NULL);
        const uint8_t *data = scanout(fd);
        close(fd);
#ifdef HOST_INTERACTIVE
        native_image = data;
#endif
        snapshot(data);
#ifdef HOST_VULKAN
        end_feedback(sequence);
#endif
    } else if (!strcmp(method, "UpdateMap")) {
        // This paired guest switches to a new complete image before each
        // full flush. The preceding synchronous ScanoutMap copied it.
        int x, y, w, h;
        g_variant_get(args, "(iiii)", &x, &y, &w, &h);
#ifdef HOST_INTERACTIVE
        if (x < 0 || y < 0 || w <= 0 || h <= 0 || (unsigned)x+w > surface_width ||
            (unsigned)y+h > surface_height) fail("invalid scanout update");
        // Firmware can update the current mapping in place during reboot.
        if (native_image && (x || y || w != W || h != H)) snapshot(native_image);
#else
        if (x || y || w != W || h != H) fail("partial update on paired output");
#endif
    } else {
#ifdef HOST_INTERACTIVE
        surface_width = surface_height = 0;
        blank();
#else
        fail("scanout disabled");
#endif
    }
    g_dbus_method_invocation_return_value(call, NULL);
}

static GDBusConnection *connect_peer(int fd, int flags) {
    GError *err = NULL;
    g_autoptr(GSocket) socket = g_socket_new_from_fd(fd, &err);
    if (!socket) fail(err->message);
    g_autoptr(GSocketConnection) stream = g_socket_connection_factory_create_connection(socket);
    GDBusConnection *peer = g_dbus_connection_new_sync(G_IO_STREAM(stream), NULL,
        G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | flags, NULL, NULL, &err);
    if (!peer) fail(err->message);
    return peer;
}

static void disconnected(GDBusConnection *peer, gboolean vanished, GError *err, void *loop) {
    g_main_loop_quit(loop);
}

#ifndef HOST_INTERACTIVE
// Optional synthetic X/Backspace probe. Use the existing private console
// connection on a separate thread, even while ScanoutMap takes a snapshot.
static int key_fd;
static void *send_keys(void *control) {
    uint8_t code;
    while (recv(key_fd, &code, 1, 0) == 1) {
        if (code != 45 && code != 14) fail("unexpected test key");
        for (int up = 0; up <= 1; ++up) {
            GError *err = NULL;
            g_autoptr(GVariant) reply = g_dbus_connection_call_sync(control, NULL,
                "/org/qemu/Display1/Console_0", BASE ".Keyboard", up ? "Release" : "Press",
                g_variant_new("(u)", (unsigned)code), NULL, G_DBUS_CALL_FLAGS_NONE, 3000, NULL, &err);
            if (!reply) fail(err->message);
        }
        if (send(key_fd, &code, 1, MSG_NOSIGNAL) != 1) fail("keyboard socket");
    }
    return NULL;
}

#endif

int main(int argc, char **argv) {
    records = stdout;
#ifdef HOST_INTERACTIVE
    if (argc >= 3 && !strcmp(argv[argc-2], "--window-fd")) {
        window_fd = atoi(argv[argc-1]);
        if (window_fd < 3) fail("invalid window link");
        argc -= 2;
        if (argc >= 3 && !strcmp(argv[argc-2], "--output-watch")) {
            output_fd = atoi(argv[argc-1]);
            if (output_fd < 3 || output_fd == window_fd) fail("invalid output watch");
            argc -= 2;
            if (argc < 3 || strcmp(argv[argc-2], "--stop-watch")) fail("missing stop watch");
            stop_fd = atoi(argv[argc-1]);
            if (stop_fd < 3 || stop_fd == window_fd || stop_fd == output_fd) fail("invalid stop watch");
            argc -= 2;
        }
    }
    if (argc > 1 && !strcmp(argv[argc-1], "--relative")) {
        relative = 1;
        --argc;
    }
    record_frames = argc == 3 && !strcmp(argv[1], "--measure");
    if (relative && record_frames) fail("measure uses the normal desktop");
    test_input = record_frames || (argc == 2 && !strcmp(argv[1], "--test-input"));
    if (argc != 1 && !test_input) fail("invalid interactive arguments");
    if (window_fd < 0 && !record_frames) fail("missing window link");
    if (record_frames) {
        int fd = atoi(argv[2]);
        if (fd < 3 || !(records = fdopen(fd, "w"))) fail("invalid measurement stream");
        setvbuf(records, NULL, _IOLBF, 0);
    }
#elif defined(HOST_VULKAN)
#ifdef HOST_LATEST
    if (argc != 1) fail("latest-ready uses the unchanged paired guest");
#endif
    if (argc >= 2) open_feedback(argv[1]);
#endif
    if (record_frames && !load_font("user/console/ascii.bin")) fail("test font");
    setvbuf(stdout, NULL, _IOLBF, 0);
    open_window();
#ifdef HOST_INTERACTIVE
    if (relative) capture_title();
#endif
#ifdef HOST_INTERACTIVE
    printf("WINDOW %u\n", window);
#endif
    GError *err = NULL;
    g_autoptr(GMainLoop) loop = g_main_loop_new(NULL, FALSE);
    g_autoptr(GDBusConnection) control = connect_peer(STDIN_FILENO, 0);
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, pair)) fail("listener socket");
    g_autoptr(GUnixFDList) fds = g_unix_fd_list_new_from_array(&pair[1], 1);
    g_autoptr(GVariant) reply = g_dbus_connection_call_with_unix_fd_list_sync(
        control, NULL, "/org/qemu/Display1/Console_0", BASE ".Console", "RegisterListener",
        g_variant_new("(h)", 0), NULL, G_DBUS_CALL_FLAGS_NONE, 5000, fds, NULL, NULL, &err);
    if (!reply) fail(err->message);
    g_clear_object(&fds);
    g_autoptr(GDBusConnection) listener = connect_peer(pair[0], G_DBUS_CONNECTION_FLAGS_DELAY_MESSAGE_PROCESSING);
    g_autoptr(GDBusNodeInfo) info = g_dbus_node_info_new_for_xml(interfaces, &err);
    if (!info) fail(err->message);
    static const GDBusInterfaceVTable callbacks = {.method_call=receive, .get_property=features};
    for (unsigned i = 0; info->interfaces[i]; ++i)
        if (!g_dbus_connection_register_object(listener, "/org/qemu/Display1/Listener", info->interfaces[i],
                                               &callbacks, NULL, NULL, &err)) fail(err->message);
    g_signal_connect(listener, "closed", G_CALLBACK(disconnected), loop);
#ifdef HOST_INTERACTIVE
    g_signal_connect(control, "closed", G_CALLBACK(disconnected), loop);
#endif
    g_dbus_connection_start_message_processing(listener);
#ifdef HOST_INTERACTIVE
    puts("CONNECTED");
    input_thread = g_thread_new("Window input", input_loop, control);
#endif
#ifndef HOST_INTERACTIVE
    GThread *keyboard = NULL;
    if (argc == 3) {
        key_fd = atoi(argv[2]);
        if (key_fd <= 2) fail("invalid keyboard socket");
        keyboard = g_thread_new("keyboard", send_keys, control);
    }
#endif
    g_main_loop_run(loop);
#ifdef HOST_INTERACTIVE
    input_stopping = 1;
    notice(0);
    g_thread_join(input_thread);
#else
    if (keyboard) {
        shutdown(key_fd, SHUT_RDWR);
        g_thread_join(keyboard);
        close(key_fd);
    }
#endif
#ifdef HOST_VULKAN
    close_window();
    if (feedback) munmap(feedback, 8192);
#endif
    for (unsigned i = 0; i < G_N_ELEMENTS(views); i++)
        if (views[i].data) munmap(views[i].data, BYTES);
    return sequence == 0;
}
