# 12 · Power and thermal

[Design by topic](../README.md) › [B · Hardware](README.md) · Previous: [11 · DMA and IOMMU](11-dma-and-iommu.md) · Next: [13 · Storage stack](../c-data/13-storage-stack.md)

**Partial.** Q35 supports idle halt, guest shutdown and reboot. Physical machine support remains open.

## Overview

Power management covers:

- Turning the machine off and resetting it, through ACPI on PCs.
- Sleep states: *suspend* keeps RAM powered, *hibernate* writes RAM to disk.
- CPU idle states and frequency scaling.
- Battery reporting and thermal throttling to keep hardware within safe temperatures.

On laptops and phones it largely decides battery life. It also needs device cooperation, because every driver must be able to stop and later restore its device.

PCs describe whole-system power with ACPI *sleep states*. This is general background. The Q35 guest uses S5 for power-off. It has no suspend path.

```mermaid
stateDiagram-v2
    S0: S0 · working
    S3: S3 · suspend, RAM stays powered
    S4: S4 · hibernate, RAM saved to disk
    S5: S5 · soft off
    [*] --> S0: power on and boot
    S0 --> S3: sleep
    S3 --> S0: wake event
    S0 --> S4: hibernate
    S4 --> S0: power on, restore the saved image
    S0 --> S5: shut down
    S5 --> S0: power on and boot
```

## How it works

Only two pieces exist:

- **Power requests.** [Init](../../../../user/init/power.odin) checks current storage barriers and active jobs before requesting a Q35 reset or power-off. The initiating shell waits for storage.
- **Idle halt.** With no task ready, the kernel halts the CPU until the next interrupt ([ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns)).
- **Quiet idle on Q35.** During indefinite idle the local APIC timer is disarmed, so a quiet CPU is not woken by a periodic tick ([ADR 046](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup)). PC keeps its periodic PIT.

### What a design must decide

These questions are open. No decision has been recorded.

- **Physical machines.** Discover the correct power-off and reset mechanisms for each qualified platform.
- **Driver duties.** How drivers save and restore device state for suspend, and how a driver that fails to stop is contained.
- **CPU states.** Who chooses CPU idle and frequency states, kernel or a user-space policy service, and with what authority.
- **Thermal policy.** How thermal limits interact with scheduling.
- **Wake events.** Which events may wake the machine, and how that permission is granted.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | The idle loop halts until an interrupt. |
| [ADR 046](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup) | Q35 disarms its timer during indefinite idle. |
| [ADR 078](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes) | The main graphical shells can request shutdown and reboot on Q35. |
| [Capacity targets](../../hardware-profiles.md#capacity-targets) | Swap and hibernation stay optional. |

## Missing and open

- **General power management.** Q35 guest tests do not establish physical device shutdown ordering.
- **Everything else.** No suspend, hibernate, frequency scaling, battery or thermal management. Suspend and power management are outside v0.1.0 ([manual 18.6](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope)).

## Related topics

[2 · Boot and startup](../a-kernel-core/02-boot-and-startup.md) · [5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** Idle handling in [`kernel/task.odin`](../../../../kernel/task.odin) and [`kernel/clock.odin`](../../../../kernel/clock.odin).
