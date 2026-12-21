// Optional X Present counter for a single-output X11 test session.
// No pixel reads. A notification does not identify displayed content.
#define _POSIX_C_SOURCE 200809L
#include <inttypes.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <xcb/present.h>

static int observe(xcb_connection_t *display, xcb_window_t root) {
    const xcb_query_extension_reply_t *ext = xcb_get_extension_data(display, &xcb_present_id);
    if (!ext || !ext->present) return 1;
    xcb_present_query_version_reply_t *version = xcb_present_query_version_reply(
        display, xcb_present_query_version(display, 1, 0), NULL);
    if (!version) return 1;
    free(version);
    uint32_t id = xcb_generate_id(display);
    xcb_generic_error_t *error = xcb_request_check(display, xcb_present_select_input_checked(
        display, id, root, XCB_PRESENT_EVENT_MASK_COMPLETE_NOTIFY));
    if (error) { free(error); return 1; }

    struct pollfd fds[] = {{.fd = 0, .events = POLLIN},
                           {.fd = xcb_get_file_descriptor(display), .events = POLLIN}};
    uint32_t serial = 1;
    uint64_t previous = 0;
    xcb_present_notify_msc(display, root, serial, 0, 0, 0);
    if (xcb_flush(display) <= 0) return 1;
    while (!xcb_connection_has_error(display)) {
        if (poll(fds, 2, 2000) <= 0) return 1;
        if (fds[0].revents) return fflush(stdout) != 0;
        xcb_generic_event_t *event;
        while ((event = xcb_poll_for_event(display))) {
            if (!event->response_type) { free(event); return 1; }
            if (event->response_type == XCB_GE_GENERIC) {
                xcb_present_complete_notify_event_t *p = (void *)event;
                if (p->extension == ext->major_opcode && p->event_type == XCB_PRESENT_EVENT_COMPLETE_NOTIFY &&
                    p->kind == XCB_PRESENT_COMPLETE_KIND_NOTIFY_MSC && p->event == id &&
                    p->window == root && p->serial == serial) {
                    // When an output sleeps some servers answer every
                    // request immediately with zero. Never spin on it.
                    // Bound the log even if a bogus counter keeps rising.
                    if (p->msc <= previous || p->msc == UINT64_MAX || serial > 262144) {
                        fprintf(stderr, "Invalid X Present counter at request %u (%" PRIu64 " -> %" PRIu64 ")\n",
                                serial, previous, p->msc);
                        free(event);
                        return 1;
                    }
                    previous = p->msc;
                    struct timespec t;
                    clock_gettime(CLOCK_MONOTONIC, &t);
                    // The server UST can be zero. Only the local receipt
                    // clock is shared with the independent window sampler.
                    printf("%u %lld %" PRIu64 " %" PRIu64 "\n", serial,
                           1000000000LL*t.tv_sec+t.tv_nsec, p->msc, p->ust);
                    xcb_present_notify_msc(display, root, ++serial, p->msc+1, 0, 0);
                    if (xcb_flush(display) <= 0 || ferror(stdout)) { free(event); return 1; }
                }
            }
            free(event);
        }
    }
    return 1;
}

int main(void) {
    int screen;
    xcb_connection_t *display = xcb_connect(NULL, &screen);
    if (xcb_connection_has_error(display)) return 1;
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(xcb_get_setup(display));
    while (screen-- > 0) xcb_screen_next(&it);
    int failed = observe(display, it.data->root);
    xcb_disconnect(display);
    if (failed) fprintf(stderr, "X Present refresh observation failed\n");
    return failed;
}
