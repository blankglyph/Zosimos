// Paired single-CPU TCG test only. Give the host one turn to submit
// an ordinary key or button release during teardown. No guest data.
#include <qemu-plugin.h>
#include <stdio.h>
#include <unistd.h>

QEMU_PLUGIN_EXPORT int qemu_plugin_version = QEMU_PLUGIN_VERSION;

static void teardown(unsigned index, void *data)
{
    static int observed;
    if (observed || access("observe-teardown", F_OK)) return;
    observed = 1;
    FILE *marker = fopen("in-teardown", "wx");
    if (!marker) return;
    fclose(marker);
    for (int i = 0; i < 100 && access("release-sent", F_OK); ++i) usleep(1000);
}

static void translate(struct qemu_plugin_tb *tb, void *data)
{
    if (qemu_plugin_tb_vaddr(tb) == ZOSIMOS_DETACH)
        qemu_plugin_register_vcpu_tb_exec_cb(tb, teardown, QEMU_PLUGIN_CB_NO_REGS, NULL);
}

QEMU_PLUGIN_EXPORT int qemu_plugin_install(qemu_plugin_id_t id, const qemu_info_t *info, int argc, char **argv)
{
    if (argc || !info->system_emulation) return -1;
    qemu_plugin_register_vcpu_tb_trans_cb(id, translate, NULL);
    return 0;
}
