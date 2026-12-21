// Native-scale, observation-only X11 window. QMP exercises input separately.
// X11 work runs on a different thread. No display call or wait holds the
// snapshot lock. Each pixmap stays reserved until its own IdleNotify.
#include <xcb/present.h>
#include <xcb/shm.h>

enum { COUNT = 3 }; // held front, submitted image, writable latest state
static struct {
    xcb_pixmap_t pixmap;
    unsigned serial;
    int held;
} slots[COUNT];
static GMutex lock;
static int ready = -1;
static uint8_t *images;
static xcb_present_event_t events;
static xcb_shm_seg_t segment;
static xcb_gcontext_t gc;
static unsigned pending;
static long long timeout_ns;

static void publish(unsigned serial, const uint8_t *data) {
    g_mutex_lock(&lock);
    if (ready < 0) {
        for (int i = 0; i < COUNT; i++)
            if (!slots[i].held) { ready = i; break; }
    }
    if (ready < 0) fail("no writable image after host stall");
    memcpy(images + ready*BYTES, data, BYTES);
    slots[ready].serial = serial;
    g_mutex_unlock(&lock);
    if (eventfd_write(wake, 1)) fail("presenter wakeup");
}

static int staged = -1;
static uint64_t next_msc;

// Upload to a private pixmap while the previous presentation is pending.
// The round trip retires the shared-memory read even if this state is
// replaced before submission. It runs independently of the VM and input.
static void stage(void) {
    g_mutex_lock(&lock);
    int i = ready;
    if (i >= 0) {
        if (staged >= 0) slots[staged].held = 0;
        ready = -1;
        slots[i].held = 1;
        staged = i;
    }
    g_mutex_unlock(&lock);
    if (i < 0) return;
    if (xcb_request_check(display, xcb_shm_put_image_checked(display, slots[i].pixmap,
        gc, W,H, 0,0,W,H, 0,0, 24, XCB_IMAGE_FORMAT_Z_PIXMAP, 0, segment, i*BYTES)))
        fail("image upload");
}

static void submit(void) {
    if (pending || staged < 0) return;
    int i = staged;
    staged = -1;
    pending = slots[i].serial;
    timeout_ns = now()+1000000000;
    printf("S %u %lld %d\n", pending, now(), i);
    xcb_present_pixmap(display, window, slots[i].pixmap, pending, 0,0,0,0,0,0,0,
                       XCB_PRESENT_OPTION_COPY, next_msc,0,0,0,NULL);
    if (xcb_flush(display) <= 0) fail("display disconnected");
}

static void feedback(xcb_generic_event_t *ev) {
    check_window(ev);
    if (ev->response_type != XCB_GE_GENERIC) return;
    xcb_present_generic_event_t *ge = (void *)ev;
    if (ge->extension != xcb_get_extension_data(display, &xcb_present_id)->major_opcode ||
        ge->event != events) return;
    if (ge->evtype == XCB_PRESENT_COMPLETE_NOTIFY) {
        xcb_present_complete_notify_event_t *c = (void *)ev;
        if (!pending || c->kind != XCB_PRESENT_COMPLETE_KIND_PIXMAP ||
            c->window != window || c->serial != pending) fail("unexpected completion");
        printf("C %u %lld %u %llu %llu\n", pending, now(), c->mode,
               (unsigned long long)c->ust, (unsigned long long)c->msc);
        next_msc = c->msc+1;
        pending = 0;
    } else if (ge->evtype == XCB_PRESENT_IDLE_NOTIFY) {
        xcb_present_idle_notify_event_t *r = (void *)ev;
        int i = 0;
        while (i < COUNT && slots[i].pixmap != r->pixmap) ++i;
        g_mutex_lock(&lock);
        if (i == COUNT || !slots[i].held || slots[i].serial != r->serial ||
            r->window != window) fail("unexpected release");
        slots[i].held = 0;
        g_mutex_unlock(&lock);
        printf("R %u %lld %d\n", r->serial, now(), i);
    }
}

static void *present_loop(void *unused) {
    struct pollfd fds[] = {{xcb_get_file_descriptor(display), POLLIN, 0}, {wake, POLLIN, 0}};
    for (;;) {
        stage();
        xcb_generic_event_t *ev;
        while ((ev = xcb_poll_for_event(display))) {
            feedback(ev);
            free(ev);
        }
        if (xcb_connection_has_error(display)) fail("X11 disconnected");
        submit();
        long long left = timeout_ns-now();
        if (pending && left <= 0) fail("presentation timed out");
        int n = poll(fds, 2, pending ? (left+999999)/1000000 : -1);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) fail("missing presentation feedback");
        eventfd_t value;
        if (fds[1].revents && eventfd_read(wake, &value)) fail("wakeup read");
    }
    return NULL;
}

static void open_window(void) {
    create_window();
    xcb_shm_query_version_reply_t *shm = xcb_shm_query_version_reply(display, xcb_shm_query_version(display), NULL);
    xcb_present_query_version_reply_t *pr = xcb_present_query_version_reply(display,
        xcb_present_query_version(display, 1, 0), NULL);
    if (!pr || !shm || shm->major_version != 1 || shm->minor_version < 2) fail("need Present and MIT-SHM 1.2");
    free(shm);
    free(pr);
    events = xcb_generate_id(display);
    xcb_present_select_input(display, events, window,
        XCB_PRESENT_EVENT_MASK_COMPLETE_NOTIFY | XCB_PRESENT_EVENT_MASK_IDLE_NOTIFY);
    gc = xcb_generate_id(display);
    xcb_create_gc(display, gc, window, 0, NULL);
    segment = xcb_generate_id(display);
    int fd = memfd_create("Zosimos presenter", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, COUNT*BYTES)) fail("image storage");
    images = mmap(NULL, COUNT*BYTES, PROT_READ|PROT_WRITE, MAP_SHARED, fd, 0);
    if (images == MAP_FAILED) fail("image mapping");
    xcb_shm_attach_fd(display, segment, fd, 1);
    for (int i = 0; i < COUNT; ++i) {
        slots[i].pixmap = xcb_generate_id(display);
        xcb_create_pixmap(display, 24, slots[i].pixmap, window, W, H);
    }
    xcb_map_window(display, window);
    xcb_flush(display);
    g_thread_unref(g_thread_new("X11 Present", present_loop, NULL));
}
