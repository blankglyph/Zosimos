// Optional timing fixture. The worker publishes only calibrated display
// reports. The receiver snapshots the latest sample with the flush reply.
#include <fcntl.h>
#include <stdatomic.h>

typedef struct {
    uint64_t serial, stamp, period, deviation, phase;
} DisplaySample;

static GMutex sample_lock;
static DisplaySample sample;
static PFN_vkGetCalibratedTimestampsKHR calibrate;
static uint64_t refresh_ns, properties_id, domains_id;
static _Atomic uint64_t delivery_ns, presenting;
static _Atomic uint64_t *feedback, *guest;
_Static_assert(sizeof(*feedback) == 8 && ATOMIC_LONG_LOCK_FREE == 2, "requires atomic shared words");

#ifndef HOST_INTERACTIVE
static void open_feedback(const char *path) {
    int fd = open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size != 8192)
        fail("invalid timing pages");
    feedback = mmap(NULL, 8192, PROT_READ|PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (feedback == MAP_FAILED) fail("mapping timing pages");
    if (memcmp((const char *)feedback+56, "ZOSCLK01", 8)) fail("unsupported timing pages");
    guest = feedback + 512;
    if (mprotect(guest, 4096, PROT_READ)) fail("protect guest reports");
}

#endif

static void init_clock(uint64_t interval, uint64_t properties, uint64_t domains) {
    if (!feedback || stage == VK_PRESENT_STAGE_REQUEST_DEQUEUED_BIT_EXT) return;
    properties_id = properties;
    domains_id = domains;
    if (clock_type == VK_TIME_DOMAIN_DEVICE_KHR) {
        VkPhysicalDeviceProperties props;
        vkGetPhysicalDeviceProperties(gpu, &props);
        PFN_vkGetPhysicalDeviceCalibrateableTimeDomainsKHR list =
            (PFN_vkGetPhysicalDeviceCalibrateableTimeDomainsKHR)
            vkGetInstanceProcAddr(instance, "vkGetPhysicalDeviceCalibrateableTimeDomainsKHR");
        VkTimeDomainKHR types[16];
        uint32_t n = G_N_ELEMENTS(types);
        if (props.limits.timestampPeriod != 1 || !list || list(gpu, &n, types) != VK_SUCCESS) return;
        int dev = 0, host = 0;
        for (unsigned i = 0; i < n; ++i) {
            dev |= types[i] == VK_TIME_DOMAIN_DEVICE_KHR;
            host |= types[i] == VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR;
        }
        if (!dev || !host) return;
        calibrate = (PFN_vkGetCalibratedTimestampsKHR)
            vkGetDeviceProcAddr(device, "vkGetCalibratedTimestampsKHR");
        if (!calibrate) return;
    } else if (clock_type != VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR) return;
    refresh_ns = interval;
}

// All timestamps in the trace and on the wire are nanoseconds.
// A change in either counter invalidates this fixed-mode experiment.
static void report_clock(uint64_t serial, uint64_t stamp, uint64_t properties, uint64_t domains) {
    if (!feedback) return;
    DisplaySample s = {serial, stamp, refresh_ns, 0, 0};
    if (properties != properties_id || domains != domains_id) refresh_ns = 0;
    if (!refresh_ns || !stamp) s.stamp = 0;
    if (s.stamp && calibrate) {
        VkCalibratedTimestampInfoKHR info[] = {
            {.sType=VK_STRUCTURE_TYPE_CALIBRATED_TIMESTAMP_INFO_KHR, .timeDomain=VK_TIME_DOMAIN_DEVICE_KHR},
            {.sType=VK_STRUCTURE_TYPE_CALIBRATED_TIMESTAMP_INFO_KHR, .timeDomain=VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR}
        };
        uint64_t pair[2];
        if (calibrate(device, 2, info, pair, &s.deviation) != VK_SUCCESS ||
            stamp > pair[0] || pair[0]-stamp > 100000000 || pair[0]-stamp >= pair[1])
            s.stamp = 0;
        else s.stamp = pair[1]-(pair[0]-stamp);
    }
    g_mutex_lock(&sample_lock);
    if (serial <= sample.serial || s.stamp <= sample.stamp) s.stamp = 0;
    // Project four consecutive reports to the same refresh. A gap,
    // reset or mode change must reacquire phase before giving advice.
    static uint64_t history[4];
    static unsigned used;
    if (!s.stamp || !sample.stamp || s.period < 3000000 || s.period > 50000000 ||
        s.stamp-sample.stamp < s.period/2 || s.stamp-sample.stamp > 3*s.period/2)
        used = 0;
    if (s.stamp && s.stamp < (1ULL << 61) && s.deviation <= 250000) {
        memmove(history+1, history, 3*sizeof(uint64_t));
        history[0] = s.stamp;
        if (used < 4) ++used;
        if (used == 4)
            s.phase = (history[0]+history[1]+history[2]+history[3]+6*s.period)/4;
    } else used = 0;
    sample = s;
    g_mutex_unlock(&sample_lock);
    fprintf(stderr, "H %lu %lu %lu %lu\n", serial, s.stamp, s.period, s.deviation);
}

static uint64_t request_id, received;
static void begin_feedback(void) {
    if (!feedback) return;
    request_id = guest[0];
    received = now();
    if (request_id > 1 && guest[5]+1 == request_id) {
        fprintf(stderr, "G %lu %lu %lu %lu %lu %lu\n",
                guest[5], guest[1], guest[2], guest[3], guest[4], guest[6]);
        fprintf(stderr, "J %lu %lu\n", guest[5], guest[7]);
        fprintf(stderr, "D %lu %lu %lu %lu %lu %lu\n",
                guest[5], guest[8], guest[9], guest[10], guest[11], guest[12]);
    }
}

static void end_feedback(unsigned serial) {
    if (!feedback || !request_id || guest[0] != request_id) return;
    g_mutex_lock(&sample_lock);
    DisplaySample s = sample;
    uint64_t active = presenting;
    g_mutex_unlock(&sample_lock);
    feedback[0] = 0;
    feedback[1] = received;
    feedback[3] = s.serial;
    feedback[4] = s.stamp;
    feedback[5] = s.period;
    feedback[6] = s.deviation;
    feedback[9] = s.phase;
    feedback[10] = delivery_ns;
    feedback[11] = active > s.serial && active < serial;
    uint64_t sent = now();
    feedback[2] = sent;
    feedback[0] = request_id;
    fprintf(stderr, "B %lu %u %lu %lu %lu\n", request_id, serial, received, sent, s.serial);
}
