# B · Hardware

[Design by topic](../README.md) · Previous group: [A · Kernel core](../a-kernel-core/README.md) · Next group: [C · Data](../c-data/README.md)

How Zosimos finds and controls devices, protects memory from them and manages power. The [hardware profiles](../../hardware-profiles.md) separate the QEMU test machines from the requirements for physical PCs. Statuses use the [legend in the topic index](../README.md#status-labels).

| # | Topic | Status | In brief |
|---|---|---|---|
| 10 | [Device discovery and drivers](10-device-discovery-and-drivers.md) | Partial | User-space drivers at fixed QEMU slots. No enumeration, USB or driver restart. |
| 11 | [DMA and IOMMU](11-dma-and-iommu.md) | Accepted design | IOMMU isolation required by the target. Drivers fully trusted today. |
| 12 | [Power and thermal](12-power-and-thermal.md) | Partial | Q35 guest power-off, reset and idle halt. |
