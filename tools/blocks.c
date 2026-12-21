// Optional QEMU plugin for tools/bench.py. Only vCPU 0 runs Zosimos.
#include <qemu-plugin.h>
#include <fcntl.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

QEMU_PLUGIN_EXPORT int qemu_plugin_version = QEMU_PLUGIN_VERSION;

// The link addresses match arch/x86_64/{kernel,user}.ld. Reserve one
// counter per possible kernel block start, plus one for all user code.
enum { KERNEL = 0x04000000, TEXT = 128 * 1024, USER = 0x40000000 };
static uint64_t *counts;

static void count(unsigned cpu, void *data) {
    if (cpu != 0) return;
    uintptr_t block = (uintptr_t)data;
    counts[block >> 16] += block & 0xffff;
}

static void translate(struct qemu_plugin_tb *tb, void *unused) {
    (void)unused;
    uint64_t pc = qemu_plugin_tb_vaddr(tb);
    uintptr_t slot;
    if (pc >= KERNEL && pc < KERNEL + TEXT) slot = pc - KERNEL;
    else if (pc >= USER && pc < USER + 0x200000) slot = TEXT;
    else return;

    // Pack the counter index and instruction count without allocating per
    // translation. A block that exits early still counts its full length.
    size_t n = qemu_plugin_tb_n_insns(tb);
    g_assert(n <= UINT16_MAX && slot <= (UINTPTR_MAX >> 16));
    qemu_plugin_register_vcpu_tb_exec_cb(tb, count, QEMU_PLUGIN_CB_NO_REGS,
                                         (void *)((slot << 16) | n));
}

QEMU_PLUGIN_EXPORT int qemu_plugin_install(qemu_plugin_id_t id, const qemu_info_t *info,
                                          int argc, char **argv) {
    if (!info->system_emulation || argc != 1 || strncmp(argv[0], "out=", 4)) return -1;
    int fd = open(argv[0] + 4, O_RDWR | O_CREAT | O_EXCL, 0600);
    if (fd < 0) return -1;
    size_t bytes = (TEXT + 1) * sizeof(*counts);
    if (ftruncate(fd, bytes) == 0)
        counts = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (!counts || counts == MAP_FAILED) return -1;
    qemu_plugin_register_vcpu_tb_trans_cb(id, translate, NULL);
    return 0;
}
