# B · Hardware

[Design by topic](../README.md) · Previous group: [A · Kernel core](../a-kernel-core/README.md) · Next group: [C · Data](../c-data/README.md)

How Zosimos finds and controls devices, protects memory from them, manages power and deals with firmware, processor differences and hardware faults. The [hardware profiles](../../hardware-profiles.md) separate the QEMU test machines from the requirements for physical PCs. Statuses use the [legend in the topic index](../README.md#status-labels).

| # | Topic | Status | In brief |
|---|---|---|---|
| 10 | [Device discovery and drivers](10-device-discovery-and-drivers.md) | Partial | PCI inventory, trusted boot claim, diagnostic driver matching, staged device activation and local Virtio recovery checks. |
| 11 | [DMA and IOMMU](11-dma-and-iommu.md) | Accepted design | IOMMU isolation required by the target. Drivers fully trusted today. |
| 12 | [Power and thermal](12-power-and-thermal.md) | Partial | Q35 guest power-off, reset and idle halt. No sleep, battery or thermal handling. |
| 39 | [Firmware and platform tables](39-firmware-and-platform-tables.md) | Partial | Static ACPI tables read at boot. No ACPI bytecode, microcode or device firmware. |
| 40 | [Processor features and topology](40-processor-features-and-topology.md) | Partial | Required features accepted. Only NX is checked and one CPU runs. |
| 41 | [Hardware errors and device health](41-hardware-errors-and-device-health.md) | Partial | Direct returns for spurious vectors 39 and 255. Wider attribution and recovery remain open. |
