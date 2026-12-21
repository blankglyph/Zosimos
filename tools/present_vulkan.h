// Opt-in host experiment. Transfer the complete guest image without shaders.
#define VK_USE_PLATFORM_XCB_KHR
#include <vulkan/vulkan.h>

#define CHECK(call) do { VkResult status = (call); if (status != VK_SUCCESS) { \
    fprintf(stderr, "Vulkan result %d for %s\n", status, #call); fail("Vulkan request failed"); \
} } while (0)
#define LOAD(fn) do { fn##_ptr = (PFN_##fn)vkGetDeviceProcAddr(device, #fn); \
    if (!fn##_ptr) fail("missing " #fn); } while (0)

enum { MAX_IMAGES = 8, TIMEOUT_NS = 1000000000, HISTORY = 16 };
static VkInstance instance;
static VkSurfaceKHR surface;
static VkPhysicalDevice gpu;
static VkDevice device;
static VkQueue queue;
static VkSwapchainKHR chain;
static uint32_t count;
static VkImage images[MAX_IMAGES];
static VkSemaphore acquired, finished[MAX_IMAGES];
static VkFence transferred;
static VkCommandPool pool;
static VkCommandBuffer cmd;
static VkDeviceMemory memory;
static VkBuffer upload;
static VkPresentStageFlagsEXT stage;
static uint64_t domain;
static VkTimeDomainKHR clock_type;
static PFN_vkWaitForPresent2KHR vkWaitForPresent2KHR_ptr;
static PFN_vkGetPastPresentationTimingEXT vkGetPastPresentationTimingEXT_ptr;
static PFN_vkSetSwapchainPresentTimingQueueSizeEXT vkSetSwapchainPresentTimingQueueSizeEXT_ptr;
static PFN_vkGetSwapchainTimeDomainPropertiesEXT vkGetSwapchainTimeDomainPropertiesEXT_ptr;
static PFN_vkGetSwapchainTimingPropertiesEXT vkGetSwapchainTimingPropertiesEXT_ptr;

#include "present_clock.h"

// The receiver writes only the latest unsent state. A transfer fence frees
// the other region independently of the swapchain's presentation lifetime.
static GMutex lock;
static uint8_t *mapped;
static unsigned latest;
static int stopping;
static GThread *worker;

#ifdef HOST_LATEST
#include "present_latest.h"
enum { UPLOAD_SLOTS = 3 };
#define PRESENT_MODE VK_PRESENT_MODE_FIFO_LATEST_READY_KHR
#else
enum { UPLOAD_SLOTS = 2 };
#define PRESENT_MODE VK_PRESENT_MODE_FIFO_KHR
static unsigned writing;

static void publish(unsigned serial, const uint8_t *data) {
    g_mutex_lock(&lock);
    // Only this GLib callback produces images. Withdraw any unsent
    // image so the worker cannot claim or rotate this slot mid-copy.
    unsigned slot = writing;
    latest = 0;
    g_mutex_unlock(&lock);
    memcpy(mapped + BYTES*slot, data, BYTES);
    g_mutex_lock(&lock);
    latest = serial;
    g_mutex_unlock(&lock);
    if (eventfd_write(wake, 1)) fail("presenter wakeup");
}

#endif

static int select_device(VkPhysicalDevice candidate, uint32_t *family, VkSurfaceCapabilitiesKHR *caps) {
    VkPhysicalDevicePresentTimingFeaturesEXT timing = {
        .sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_TIMING_FEATURES_EXT};
    VkPhysicalDevicePresentWait2FeaturesKHR wait = {
        .sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_WAIT_2_FEATURES_KHR, .pNext=&timing};
    VkPhysicalDevicePresentId2FeaturesKHR id = {
        .sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_ID_2_FEATURES_KHR, .pNext=&wait};
    VkPhysicalDeviceFeatures2 features = {.sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext=&id};
#ifdef HOST_LATEST
    if (!supports_latest(candidate)) return 0;
    VkPhysicalDevicePresentModeFifoLatestReadyFeaturesKHR mode = {
        .sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_MODE_FIFO_LATEST_READY_FEATURES_KHR};
    timing.pNext = &mode;
#endif
    vkGetPhysicalDeviceFeatures2(candidate, &features);
#ifdef HOST_LATEST
    if (!mode.presentModeFifoLatestReady) return 0;
#endif
    if (!id.presentId2 || !wait.presentWait2 || !timing.presentTiming) return 0;
    VkPresentTimingSurfaceCapabilitiesEXT tc = {.sType=VK_STRUCTURE_TYPE_PRESENT_TIMING_SURFACE_CAPABILITIES_EXT};
    VkSurfaceCapabilitiesPresentWait2KHR wc = {.sType=VK_STRUCTURE_TYPE_SURFACE_CAPABILITIES_PRESENT_WAIT_2_KHR, .pNext=&tc};
    VkSurfaceCapabilitiesPresentId2KHR ic = {.sType=VK_STRUCTURE_TYPE_SURFACE_CAPABILITIES_PRESENT_ID_2_KHR, .pNext=&wc};
    VkSurfaceCapabilities2KHR result = {.sType=VK_STRUCTURE_TYPE_SURFACE_CAPABILITIES_2_KHR, .pNext=&ic};
    VkPhysicalDeviceSurfaceInfo2KHR info = {.sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SURFACE_INFO_2_KHR, .surface=surface};
#ifdef HOST_LATEST
    VkSurfacePresentModeKHR requested = {.sType=VK_STRUCTURE_TYPE_SURFACE_PRESENT_MODE_KHR,
                                         .presentMode=PRESENT_MODE};
    info.pNext = &requested;
#endif
    CHECK(vkGetPhysicalDeviceSurfaceCapabilities2KHR(candidate, &info, &result));
    *caps = result.surfaceCapabilities;
    if (!tc.presentTimingSupported || !wc.presentWait2Supported || !ic.presentId2Supported ||
        !(caps->supportedUsageFlags & VK_IMAGE_USAGE_TRANSFER_DST_BIT) ||
        !(caps->supportedCompositeAlpha & VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR) ||
        caps->currentTransform != VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR ||
        caps->currentExtent.width != W || caps->currentExtent.height != H) return 0;
#ifdef HOST_LATEST
    caps->minImageCount = MAX(4u, caps->minImageCount);
    if (caps->minImageCount > MAX_IMAGES ||
        (caps->maxImageCount && caps->minImageCount > caps->maxImageCount)) return 0;
#endif
    stage = 0;
    const VkPresentStageFlagBitsEXT stages[] = {VK_PRESENT_STAGE_REQUEST_DEQUEUED_BIT_EXT,
        VK_PRESENT_STAGE_IMAGE_FIRST_PIXEL_OUT_BIT_EXT, VK_PRESENT_STAGE_IMAGE_FIRST_PIXEL_VISIBLE_BIT_EXT};
    for (unsigned i = 0; i < G_N_ELEMENTS(stages); ++i)
        if (tc.presentStageQueries & stages[i]) stage = stages[i];
    if (!stage) return 0;
#ifdef HOST_LATEST
    if (stage == VK_PRESENT_STAGE_REQUEST_DEQUEUED_BIT_EXT) return 0;
#endif
    uint32_t n;
    CHECK(vkGetPhysicalDeviceSurfaceFormatsKHR(candidate, surface, &n, NULL));
    g_autofree VkSurfaceFormatKHR *formats = g_new(VkSurfaceFormatKHR, n);
    CHECK(vkGetPhysicalDeviceSurfaceFormatsKHR(candidate, surface, &n, formats));
    unsigned i = 0;
    while (i < n && (formats[i].format != VK_FORMAT_B8G8R8A8_UNORM ||
                     formats[i].colorSpace != VK_COLOR_SPACE_SRGB_NONLINEAR_KHR)) ++i;
    if (i == n) return 0;
    vkGetPhysicalDeviceQueueFamilyProperties(candidate, &n, NULL);
    g_autofree VkQueueFamilyProperties *queues = g_new(VkQueueFamilyProperties, n);
    vkGetPhysicalDeviceQueueFamilyProperties(candidate, &n, queues);
    for (i = 0; i < n; ++i) {
        VkBool32 supported;
        CHECK(vkGetPhysicalDeviceSurfaceSupportKHR(candidate, i, surface, &supported));
        if (supported && (queues[i].queueFlags & VK_QUEUE_GRAPHICS_BIT)) {
            *family = i;
            return 1;
        }
    }
    return 0;
}

static void create_device(void) {
    const char *extensions[] = {
#ifdef HOST_LATEST
        VK_KHR_SURFACE_MAINTENANCE_1_EXTENSION_NAME,
#endif
        VK_KHR_SURFACE_EXTENSION_NAME, VK_KHR_XCB_SURFACE_EXTENSION_NAME,
        VK_KHR_GET_SURFACE_CAPABILITIES_2_EXTENSION_NAME};
    VkApplicationInfo app = {.sType=VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion=VK_API_VERSION_1_3,
                             .pApplicationName="Zosimos host presenter"};
    VkInstanceCreateInfo ci = {.sType=VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo=&app,
        .enabledExtensionCount=G_N_ELEMENTS(extensions), .ppEnabledExtensionNames=extensions};
    CHECK(vkCreateInstance(&ci, NULL, &instance));
    VkXcbSurfaceCreateInfoKHR wi = {.sType=VK_STRUCTURE_TYPE_XCB_SURFACE_CREATE_INFO_KHR,
                                    .connection=display, .window=window};
    CHECK(vkCreateXcbSurfaceKHR(instance, &wi, NULL, &surface));
    uint32_t n, family = 0;
    CHECK(vkEnumeratePhysicalDevices(instance, &n, NULL));
    g_autofree VkPhysicalDevice *devices = g_new(VkPhysicalDevice, n);
    CHECK(vkEnumeratePhysicalDevices(instance, &n, devices));
    VkSurfaceCapabilitiesKHR caps = {0};
    for (unsigned i = 0; i < n; ++i)
        if (select_device(devices[i], &family, &caps)) { gpu = devices[i]; break; }
#ifdef HOST_LATEST
    if (!gpu) fail("need FIFO latest-ready, four images, present_wait2 and display-stage timing");
#else
    if (!gpu) fail("need native-size BGRA8 FIFO with present_id2, present_wait2 and present_timing");
#endif
    VkPhysicalDeviceProperties properties;
    vkGetPhysicalDeviceProperties(gpu, &properties);
    fprintf(stderr, "Vulkan device %s, driver %u\n", properties.deviceName, properties.driverVersion);
    float priority = 1;
    VkDeviceQueueCreateInfo qi = {.sType=VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex=family, .queueCount=1, .pQueuePriorities=&priority};
    const char *required[] = {
#ifdef HOST_LATEST
        VK_KHR_PRESENT_MODE_FIFO_LATEST_READY_EXTENSION_NAME,
#endif
        VK_KHR_SWAPCHAIN_EXTENSION_NAME, VK_KHR_PRESENT_ID_2_EXTENSION_NAME,
        VK_KHR_PRESENT_WAIT_2_EXTENSION_NAME, VK_EXT_PRESENT_TIMING_EXTENSION_NAME,
        VK_KHR_CALIBRATED_TIMESTAMPS_EXTENSION_NAME};
    VkPhysicalDevicePresentTimingFeaturesEXT timing = {
        .sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_TIMING_FEATURES_EXT, .presentTiming=VK_TRUE};
    VkPhysicalDevicePresentWait2FeaturesKHR wait = {.sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_WAIT_2_FEATURES_KHR,
        .pNext=&timing, .presentWait2=VK_TRUE};
    VkPhysicalDevicePresentId2FeaturesKHR id = {.sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_ID_2_FEATURES_KHR,
        .pNext=&wait, .presentId2=VK_TRUE};
#ifdef HOST_LATEST
    VkPhysicalDevicePresentModeFifoLatestReadyFeaturesKHR mode = {
        .sType=VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_MODE_FIFO_LATEST_READY_FEATURES_KHR,
        .presentModeFifoLatestReady=VK_TRUE};
    timing.pNext = &mode;
#endif
    VkDeviceCreateInfo di = {.sType=VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .pNext=&id,
        .queueCreateInfoCount=1, .pQueueCreateInfos=&qi, .enabledExtensionCount=G_N_ELEMENTS(required),
        .ppEnabledExtensionNames=required};
    CHECK(vkCreateDevice(gpu, &di, NULL, &device));
    vkGetDeviceQueue(device, family, 0, &queue);
    LOAD(vkWaitForPresent2KHR);
    LOAD(vkSetSwapchainPresentTimingQueueSizeEXT);
    LOAD(vkGetPastPresentationTimingEXT);
    LOAD(vkGetSwapchainTimeDomainPropertiesEXT);
    LOAD(vkGetSwapchainTimingPropertiesEXT);

    VkSwapchainCreateInfoKHR sc = {.sType=VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
        .flags=VK_SWAPCHAIN_CREATE_PRESENT_TIMING_BIT_EXT | VK_SWAPCHAIN_CREATE_PRESENT_ID_2_BIT_KHR |
               VK_SWAPCHAIN_CREATE_PRESENT_WAIT_2_BIT_KHR, .surface=surface,
        .minImageCount=MAX(2u, caps.minImageCount), .imageFormat=VK_FORMAT_B8G8R8A8_UNORM,
        .imageColorSpace=VK_COLOR_SPACE_SRGB_NONLINEAR_KHR, .imageExtent={W,H}, .imageArrayLayers=1,
        .imageUsage=VK_IMAGE_USAGE_TRANSFER_DST_BIT, .imageSharingMode=VK_SHARING_MODE_EXCLUSIVE,
        .preTransform=caps.currentTransform, .compositeAlpha=VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
        .presentMode=PRESENT_MODE, .clipped=VK_FALSE};
    CHECK(vkCreateSwapchainKHR(device, &sc, NULL, &chain));
    count = MAX_IMAGES;
    CHECK(vkGetSwapchainImagesKHR(device, chain, &count, images));
    VkCommandPoolCreateInfo pi = {.sType=VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .flags=VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, .queueFamilyIndex=family};
    CHECK(vkCreateCommandPool(device, &pi, NULL, &pool));
    VkCommandBufferAllocateInfo ai = {.sType=VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool=pool, .commandBufferCount=1, .level=VK_COMMAND_BUFFER_LEVEL_PRIMARY};
    CHECK(vkAllocateCommandBuffers(device, &ai, &cmd));
}

static void allocate_upload(void) {
    VkSemaphoreCreateInfo si = {.sType=VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
    CHECK(vkCreateSemaphore(device, &si, NULL, &acquired));
    for (unsigned i=0; i<count; ++i)
        CHECK(vkCreateSemaphore(device, &si, NULL, &finished[i]));
    VkFenceCreateInfo fi = {.sType=VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    CHECK(vkCreateFence(device, &fi, NULL, &transferred));
    VkBufferCreateInfo bi = {.sType=VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size=BYTES*UPLOAD_SLOTS, .usage=VK_BUFFER_USAGE_TRANSFER_SRC_BIT, .sharingMode=VK_SHARING_MODE_EXCLUSIVE};
    CHECK(vkCreateBuffer(device, &bi, NULL, &upload));
    VkMemoryRequirements requirements;
    vkGetBufferMemoryRequirements(device, upload, &requirements);
    VkPhysicalDeviceMemoryProperties props;
    vkGetPhysicalDeviceMemoryProperties(gpu, &props);
    VkMemoryPropertyFlags need = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    unsigned i=0;
    while (i<props.memoryTypeCount && (!(requirements.memoryTypeBits & (1u<<i)) ||
           (props.memoryTypes[i].propertyFlags & need) != need)) ++i;
    if (i == props.memoryTypeCount) fail("need coherent upload memory");
    VkMemoryAllocateInfo mi = {.sType=VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                               .allocationSize=requirements.size, .memoryTypeIndex=i};
    CHECK(vkAllocateMemory(device, &mi, NULL, &memory));
    CHECK(vkBindBufferMemory(device, upload, memory, 0));
    void *data;
    CHECK(vkMapMemory(device, memory, 0, VK_WHOLE_SIZE, 0, &data));
    mapped = data;
}

static void init_timing(void) {
    CHECK(vkSetSwapchainPresentTimingQueueSizeEXT_ptr(device, chain, HISTORY));
    VkSwapchainTimingPropertiesEXT props = {.sType=VK_STRUCTURE_TYPE_SWAPCHAIN_TIMING_PROPERTIES_EXT};
    uint64_t counter;
    CHECK(vkGetSwapchainTimingPropertiesEXT_ptr(device, chain, &props, &counter));
    uint64_t properties = counter;
    VkTimeDomainKHR domains[16];
    uint64_t ids[16];
    VkSwapchainTimeDomainPropertiesEXT td = {.sType=VK_STRUCTURE_TYPE_SWAPCHAIN_TIME_DOMAIN_PROPERTIES_EXT,
        .timeDomainCount=G_N_ELEMENTS(ids), .pTimeDomains=domains, .pTimeDomainIds=ids};
    CHECK(vkGetSwapchainTimeDomainPropertiesEXT_ptr(device, chain, &td, &counter));
    unsigned i = 0;
    while (i < td.timeDomainCount && domains[i] != VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR) ++i;
    if (!td.timeDomainCount) fail("no supported presentation clock");
    if (i == td.timeDomainCount) i = 0;
    clock_type = domains[i];
    fprintf(stderr, "Presentation clock %d, stage %u\n", clock_type, stage);
    domain = ids[i];
    init_clock(props.refreshDuration, properties, counter);
#ifdef HOST_LATEST
    RECORD("L %u %d %llu %llu %u\n", stage, clock_type, (unsigned long long)domain,
#else
    RECORD("V %u %d %llu %llu %u\n", stage, clock_type, (unsigned long long)domain,
#endif
           (unsigned long long)props.refreshDuration, count);
}

// Results may trail wait completion. Request one stage per serial and
// drain only complete reports. Never synthesize a timestamp for missing data.
static unsigned outstanding;
static void collect(void) {
    if (!outstanding) return;
    VkPastPresentationTimingInfoEXT info = {.sType=VK_STRUCTURE_TYPE_PAST_PRESENTATION_TIMING_INFO_EXT,
                                             .swapchain=chain};
    VkPresentStageTimeEXT stamps[HISTORY];
    VkPastPresentationTimingEXT timings[HISTORY];
    for (unsigned i=0; i<HISTORY; ++i)
        timings[i] = (VkPastPresentationTimingEXT){.sType=VK_STRUCTURE_TYPE_PAST_PRESENTATION_TIMING_EXT,
            .presentStageCount=1, .pPresentStages=&stamps[i]};
    VkPastPresentationTimingPropertiesEXT results = {
        .sType=VK_STRUCTURE_TYPE_PAST_PRESENTATION_TIMING_PROPERTIES_EXT,
        .presentationTimingCount=HISTORY, .pPresentationTimings=timings};
    CHECK(vkGetPastPresentationTimingEXT_ptr(device, &info, &results));
    for (unsigned i=0; i<results.presentationTimingCount; ++i) {
        VkPastPresentationTimingEXT *t = &timings[i];
        if (!outstanding || !t->reportComplete || t->timeDomainId != domain ||
            t->timeDomain != clock_type || t->presentStageCount != 1 ||
            stamps[i].stage != stage) fail("unexpected present timing record");
        RECORD("T %llu %llu\n", (unsigned long long)t->presentId, (unsigned long long)stamps[i].time);
#ifdef HOST_INTERACTIVE
        if (stamps[i].time) display_ready(t->presentId);
#endif
        report_clock(t->presentId, stamps[i].time, results.timingPropertiesCounter, results.timeDomainsCounter);
        --outstanding;
    }
}

static void transfer(unsigned slot, unsigned image) {
    CHECK(vkResetCommandBuffer(cmd, 0));
    VkCommandBufferBeginInfo begin = {.sType=VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
                                      .flags=VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT};
    CHECK(vkBeginCommandBuffer(cmd, &begin));
    VkImageMemoryBarrier barrier = {.sType=VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcQueueFamilyIndex=VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex=VK_QUEUE_FAMILY_IGNORED,
        .oldLayout=VK_IMAGE_LAYOUT_UNDEFINED, .newLayout=VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        .image=images[image], .subresourceRange={VK_IMAGE_ASPECT_COLOR_BIT,0,1,0,1},
        .dstAccessMask=VK_ACCESS_TRANSFER_WRITE_BIT};
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                         0,0,NULL,0,NULL,1,&barrier);
    VkBufferImageCopy copy = {.bufferOffset=slot*BYTES, .imageExtent={W,H,1},
                              .imageSubresource={VK_IMAGE_ASPECT_COLOR_BIT,0,0,1}};
    vkCmdCopyBufferToImage(cmd, upload, images[image], VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1,&copy);
    barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    barrier.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
    barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
    barrier.dstAccessMask = 0;
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT,
                         0,0,NULL,0,NULL,1,&barrier);
    CHECK(vkEndCommandBuffer(cmd));
    VkPipelineStageFlags wait = VK_PIPELINE_STAGE_TRANSFER_BIT;
    // The presentation semaphore belongs to this swapchain image. Reuse it
    // only on reacquisition, after the image-available semaphore is consumed.
    VkSubmitInfo submit = {.sType=VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .waitSemaphoreCount=1, .pWaitSemaphores=&acquired, .pWaitDstStageMask=&wait,
        .commandBufferCount=1, .pCommandBuffers=&cmd,
        .signalSemaphoreCount=1, .pSignalSemaphores=&finished[image]};
    CHECK(vkQueueSubmit(queue, 1, &submit, transferred));
}

static void present(unsigned slot, uint64_t serial) {
#ifdef HOST_LATEST
    long long began = now();
#else
    long long began = feedback ? now() : 0;
#endif
    uint32_t image;
    CHECK(vkAcquireNextImageKHR(device, chain, TIMEOUT_NS, acquired, VK_NULL_HANDLE, &image));
#ifdef HOST_LATEST
    RECORD("S %llu %lld %u %lld\n", (unsigned long long)serial, now(), slot, began);
#else
    RECORD("S %llu %lld %u\n", (unsigned long long)serial, now(), slot);
#endif
    transfer(slot, image);
    VkPresentTimingInfoEXT request = {.sType=VK_STRUCTURE_TYPE_PRESENT_TIMING_INFO_EXT,
                                       .timeDomainId=domain, .presentStageQueries=stage};
    VkPresentTimingsInfoEXT timings = {.sType=VK_STRUCTURE_TYPE_PRESENT_TIMINGS_INFO_EXT,
                                        .swapchainCount=1, .pTimingInfos=&request};
    VkPresentId2KHR id = {.sType=VK_STRUCTURE_TYPE_PRESENT_ID_2_KHR, .pNext=&timings,
                          .swapchainCount=1, .pPresentIds=&serial};
    VkPresentInfoKHR info = {.sType=VK_STRUCTURE_TYPE_PRESENT_INFO_KHR, .pNext=&id,
        .waitSemaphoreCount=1, .pWaitSemaphores=&finished[image], .swapchainCount=1,
        .pSwapchains=&chain, .pImageIndices=&image};
    CHECK(vkQueuePresentKHR(queue, &info));
#ifdef HOST_LATEST
    long long queued = now();
#endif
    ++outstanding;
    CHECK(vkWaitForFences(device, 1, &transferred, VK_TRUE, TIMEOUT_NS));
    CHECK(vkResetFences(device, 1, &transferred));
    if (feedback) delivery_ns = now()-began;
#ifdef HOST_LATEST
    RECORD("R %llu %lld %u %lld\n", (unsigned long long)serial, now(), slot, queued);
    track_present(serial);
#else
    RECORD("R %llu %lld %u\n", (unsigned long long)serial, now(), slot);
    VkPresentWait2InfoKHR wait = {.sType=VK_STRUCTURE_TYPE_PRESENT_WAIT_2_INFO_KHR,
                                   .presentId=serial, .timeout=TIMEOUT_NS};
    CHECK(vkWaitForPresent2KHR_ptr(device, chain, &wait));
    RECORD("W %llu %lld\n", (unsigned long long)serial, now());
    collect();
#endif
}

static void *present_loop(void *unused) {
    struct pollfd fds[] = {
#ifdef HOST_INTERACTIVE
        {-1, 0, 0}, // The input thread drains X11 even during a blocked GPU call.
#else
        {xcb_get_file_descriptor(display), POLLIN, 0},
#endif
        {wake, POLLIN, 0}
    };
    long long deadline = 0;
    for (;;) {
#ifndef HOST_INTERACTIVE
        xcb_generic_event_t *ev;
        while ((ev = xcb_poll_for_event(display))) {
            check_window(ev);
            free(ev);
        }
        if (xcb_connection_has_error(display)) fail("X11 disconnected");
#endif
#ifdef HOST_LATEST
        // Leave timing queries off the upload path. Drain on idle or
        // before exhausting the fixed report capacity under steady load.
        if (outstanding >= HISTORY/2) collect();
        if (outstanding == HISTORY) fail("timing backlog");
        g_mutex_lock(&lock);
        unsigned busy = pending_count;
        unsigned serial = busy < G_N_ELEMENTS(pending) ? latest : 0, slot = ready_slot;
#ifdef HOST_INTERACTIVE
        if (!visible) serial = 0;
#endif
        if (serial) {
            latest = 0;
            reading = slot;
        }
#else
        unsigned busy = 0;
        g_mutex_lock(&lock);
        unsigned serial = latest, slot = writing;
        if (serial) {
            latest = 0;
            writing ^= 1;
            if (feedback) presenting = serial;
        }
#endif
        int done = stopping;
        g_mutex_unlock(&lock);
        if (done) return NULL;
        if (serial) {
            present(slot, serial);
            if (feedback) presenting = 0;
            deadline = now()+TIMEOUT_NS;
            continue;
        }
        if (outstanding && !busy) {
            collect();
            if (outstanding && now() > deadline) fail("no driver timing feedback");
        }
        int n = poll(fds, 2, outstanding && !busy ? 5 : -1);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) fail("display poll");
        eventfd_t value;
        if (fds[1].revents && eventfd_read(wake, &value)) fail("wakeup read");
    }
}

static void open_window(void) {
    create_window();
    xcb_map_window(display, window);
    xcb_flush(display);
    create_device();
    allocate_upload();
    init_timing();
#ifdef HOST_LATEST
    waiter = g_thread_new("Presentation waits", wait_loop, NULL);
#endif
    worker = g_thread_new("Vulkan presenter", present_loop, NULL);
}

static void close_window(void) {
    g_mutex_lock(&lock);
    stopping = 1;
    g_mutex_unlock(&lock);
    if (eventfd_write(wake, 1)) fail("worker shutdown");
    g_thread_join(worker);
#ifdef HOST_LATEST
    g_mutex_lock(&lock);
    drained = 1;
    g_cond_signal(&submitted);
    g_mutex_unlock(&lock);
    g_thread_join(waiter);
    g_cond_clear(&submitted);
#endif
    CHECK(vkDeviceWaitIdle(device));
    vkDestroyCommandPool(device, pool, NULL);
    vkDestroyFence(device, transferred, NULL);
    vkDestroySemaphore(device, acquired, NULL);
    for (unsigned i=0; i<count; ++i) vkDestroySemaphore(device, finished[i], NULL);
    vkUnmapMemory(device, memory);
    vkDestroyBuffer(device, upload, NULL);
    vkFreeMemory(device, memory, NULL);
    vkDestroySwapchainKHR(device, chain, NULL);
    vkDestroyDevice(device, NULL);
    vkDestroySurfaceKHR(instance, surface, NULL);
    vkDestroyInstance(instance, NULL);
    xcb_disconnect(display);
    close(wake);
}
