// Experimental host worker only. The rendering thread owns the Vulkan
// queue and timing reports. Only the presentation wait runs concurrently.
static GThread *waiter;
static GCond submitted;
static uint64_t pending[2];
static unsigned pending_count;
static int drained;

static int supports_latest(VkPhysicalDevice candidate) {
    uint32_t n;
    CHECK(vkEnumerateDeviceExtensionProperties(candidate, NULL, &n, NULL));
    g_autofree VkExtensionProperties *props = g_new(VkExtensionProperties, n);
    CHECK(vkEnumerateDeviceExtensionProperties(candidate, NULL, &n, props));
    unsigned i = 0;
    while (i < n && strcmp(props[i].extensionName, VK_KHR_PRESENT_MODE_FIFO_LATEST_READY_EXTENSION_NAME)) ++i;
    if (i == n) return 0;
    CHECK(vkGetPhysicalDeviceSurfacePresentModesKHR(candidate, surface, &n, NULL));
    g_autofree VkPresentModeKHR *modes = g_new(VkPresentModeKHR, n);
    CHECK(vkGetPhysicalDeviceSurfacePresentModesKHR(candidate, surface, &n, modes));
    for (i = 0; i < n; ++i)
        if (modes[i] == VK_PRESENT_MODE_FIFO_LATEST_READY_KHR) return 1;
    return 0;
}

// One replaceable complete state remains readable during the next copy.
// Keep both separate from any slot still held by the transfer fence.
static unsigned ready_slot, reading = 3;

static void publish(unsigned serial, const uint8_t *data) {
    g_mutex_lock(&lock);
    unsigned slot = 0;
#ifdef HOST_INTERACTIVE
    // Retain the last complete host copy for remap and exposure.
    while (slot == reading || slot == ready_slot) ++slot;
#else
    while (slot == reading || (latest && slot == ready_slot)) ++slot;
#endif
    g_mutex_unlock(&lock);
    memcpy(mapped + BYTES*slot, data, BYTES);
    g_mutex_lock(&lock);
    ready_slot = slot;
    latest = serial;
    g_mutex_unlock(&lock);
    if (eventfd_write(wake, 1)) fail("presenter wakeup");
}

// Only one producer. It checks the limit before acquisition and cannot
// start a new upload until the previous transfer has released its slot.
static void track_present(uint64_t serial) {
    g_mutex_lock(&lock);
    if (pending_count == G_N_ELEMENTS(pending)) fail("presentation limit");
    reading = 3;
    pending[pending_count++] = serial;
    g_cond_signal(&submitted);
    g_mutex_unlock(&lock);
}

static void *wait_loop(void *unused) {
    for (;;) {
        g_mutex_lock(&lock);
        while (!pending_count && !drained) g_cond_wait(&submitted, &lock);
        if (!pending_count) {
            g_mutex_unlock(&lock);
            return NULL;
        }
        uint64_t serial = pending[0];
        g_mutex_unlock(&lock);
        VkPresentWait2InfoKHR wait = {.sType=VK_STRUCTURE_TYPE_PRESENT_WAIT_2_INFO_KHR,
                                       .presentId=serial, .timeout=TIMEOUT_NS};
        CHECK(vkWaitForPresent2KHR_ptr(device, chain, &wait));
        // W can mean replacement. Only the serial-matched display-stage
        // report can provide driver timing, independently of wait order.
        RECORD("W %llu %lld\n", (unsigned long long)serial, now());
        g_mutex_lock(&lock);
        if (--pending_count) pending[0] = pending[1];
        g_mutex_unlock(&lock);
        if (eventfd_write(wake, 1)) fail("completion wakeup");
    }
}
