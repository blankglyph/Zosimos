# 12 · Power and thermal

[Design by topic](../README.md) › [B · Hardware](README.md) · Previous: [11 · DMA and IOMMU](11-dma-and-iommu.md) · Next: [39 · Firmware and platform tables](39-firmware-and-platform-tables.md)

**Status: Partial.** Q35 supports idle halt, guest shutdown and reboot. Sleep, thermal and battery handling and physical machines remain open.

## Overview

Power management covers:

- Turning the machine off and resetting it, through ACPI on PCs.
- Sleep states: *suspend* keeps RAM powered, *hibernate* writes RAM to disk.
- CPU idle states and frequency scaling.
- Battery reporting and thermal throttling to keep hardware within safe temperatures.

On laptops and phones it largely decides battery life. It also needs device cooperation, because every driver must be able to stop and later restore its device.

## How it works

Three pieces exist: a guarded shutdown and reboot on Q35, an idle halt, and a timer that stops during indefinite idle.

### Shutdown and reboot

The kernel turns the machine off only after storage has confirmed that saved work is durable ([ADR 078](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes)):

```mermaid
sequenceDiagram
    participant S as Main shell
    participant P as Each storage provider
    participant I as Init
    participant K as Kernel
    S->>P: prepare for power change
    P->>P: finish earlier work, flush the drive
    P-->>S: a grant that holds new writes back
    Note over S,P: repeated per provider, eight seconds in total
    S->>I: request shutdown or reboot
    I->>I: check commands, drafts and every provider
    alt everything is ready
        I->>K: power off or reset
    else something is pending or failed
        I-->>S: refuse, the system stays on
        S->>P: release the grants, writes resume
    end
```

Init never waits for a disk, so a slow drive cannot stall it. A pending draft, running command or open window application refuses the request instead of losing work. The [Start menu](../../../guides/desktop.md) follows the same sequence through a separate shutdown helper. Drivers and other devices receive no shutdown request of their own. The [kernel](../../../../kernel/power.odin) recognizes only the QEMU Q35 chipset and uses its known power-off value.

### Idle

- **Idle halt.** With no task ready, the kernel halts the CPU until the next interrupt ([ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns)).
- **Quiet idle on Q35.** During indefinite idle the local APIC timer is disarmed, so a quiet CPU is not woken by a periodic tick ([ADR 046](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup)). PC keeps its periodic PIT.

Processors also offer deeper idle states that save more power but take longer to leave. The kernel uses only the basic halt and never requests a deeper state or a different clock speed.

### Sleep states

This section is general background. Zosimos has no sleep path.

| State | What stays powered | What wakes it |
|---|---|---|
| Working (S0) | Everything in use | — |
| Low-power idle (part of S0) | RAM. Devices and processors rest in their lowest states. | Any interrupt the OS leaves enabled |
| Suspend to RAM (S3) | RAM and wake sources. Firmware runs first on resume. | A limited set of devices |
| Hibernate (S4) | Nothing essential. RAM was written to disk. | Power button or a wake source |
| Soft off (S5) | Nothing essential | Power button or a wake source |

```mermaid
stateDiagram-v2
    S0: S0 · working
    LP: S0 · low-power idle, programs stopped
    S3: S3 · suspend, RAM stays powered
    S4: S4 · hibernate, RAM saved to disk
    S5: S5 · soft off
    [*] --> S0: power on and boot
    S0 --> LP: sleep on machines without S3
    LP --> S0: interrupt
    S0 --> S3: sleep on machines with S3
    S3 --> S0: wake event
    S0 --> S4: hibernate
    S4 --> S0: power on, restore the saved image
    S0 --> S5: shut down
    S5 --> S0: power on and boot
```

The two kinds of sleep place different demands on an OS. In S3 the firmware removes power from most devices, so drivers must set them up again. In [low-power idle](https://docs.kernel.org/admin-guide/pm/sleep-states.html) the OS itself must bring every device and processor to rest, and one busy device can keep the whole machine awake. [Many newer PCs](https://learn.microsoft.com/en-us/windows-hardware/design/device-experiences/modern-standby) offer low-power idle in place of S3, so the machines chosen for qualification decide which path is needed.

### Heat and batteries

A PC protects itself from heat by slowing down, then by switching off. The OS can act earlier, for example by running a fan, lowering a limit or warning the user. On most PCs the temperature zones, fans, lid and battery are described in [ACPI bytecode](39-firmware-and-platform-tables.md), which nothing in Zosimos reads. None of this runs yet.

### What a design must decide

These questions are open. No decision has been recorded.

- **Physical machines.** Discover the correct power-off and reset mechanisms for each qualified platform.
- **Which sleep first.** Does the first physical target need S3, low-power idle or neither? What does closing the lid do until then?
- **Order.** In what order do applications, services, drivers and the kernel stop and return? Who may delay or refuse, and for how long?
- **Unsaved work.** Shutdown refuses while a draft is pending. Should sleep do the same, or keep the draft in memory and flush storage only?
- **Driver duties.** How drivers save and restore device state for suspend, and how a driver that fails to stop is contained.
- **Grants across sleep.** Do device grants, DMA mappings and interrupts survive, or does the kernel issue fresh ones on resume?
- **Changes while asleep.** What happens when a drive, display or keyboard was removed or replaced before the machine wakes?
- **Time.** Does monotonic time include the time asleep? What happens to deadlines that passed ([9 · Time](../a-kernel-core/09-time.md))?
- **Locking.** Is the screen locked before the first frame appears after waking ([16 · Identity and authentication](../d-security/16-identity-and-authentication.md))?
- **Wake events.** Which events may wake the machine, and how that permission is granted.
- **CPU states.** Who chooses CPU idle and frequency states, kernel or a user-space policy service, and with what authority. How is added wake-up delay kept from harming input?
- **Thermal policy.** How thermal limits interact with scheduling.
- **Emergencies.** At a critical temperature or an empty battery, how much time is left to protect work, and which steps are skipped?
- **Staying awake.** May an application keep the machine awake, and can the user see which one does?
- **Evidence.** A virtual machine can test ordering and recovery. What must be measured on a physical machine?

## Design decisions

| Record | Choice |
|---|---|
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | The idle loop halts until an interrupt. |
| [ADR 046](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup) | Q35 disarms its timer during indefinite idle. |
| [ADR 078](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes) | The main graphical shells can request shutdown and reboot on Q35. Hold storage quiet from the flush until power changes, and refuse if work is pending. Suspend and a general driver shutdown protocol are separate work. |
| [Capacity targets](../../hardware-profiles.md#capacity-targets) | Swap and hibernation stay optional. |
| [Q35 guest power](../../hardware-profiles.md#processor-and-platform-requirements) | Limit the built-in power controls to the supported QEMU grid. Physical machines need separate discovery and qualification. |
| [HW-16](../../hardware-profiles.md#moving-an-installation) | Treat a move with the power off and a removal while running as different cases. |

## Missing and open

- **Shutdown.** Drivers get no shutdown request. Q35 guest tests do not establish physical device shutdown ordering.
- **Everything else.** No suspend, low-power idle, hibernate, frequency scaling, battery or thermal management. Suspend and power management are outside v0.1.0 ([manual 18.6](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope)).

## Related topics

[2 · Boot and startup](../a-kernel-core/02-boot-and-startup.md) · [5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md) · [9 · Time](../a-kernel-core/09-time.md) · [10 · Device discovery and drivers](10-device-discovery-and-drivers.md) · [39 · Firmware and platform tables](39-firmware-and-platform-tables.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** Power requests in [`user/shell/power.odin`](../../../../user/shell/power.odin), [`user/filesystem/power.odin`](../../../../user/filesystem/power.odin), [`user/init/power.odin`](../../../../user/init/power.odin) and [`kernel/power.odin`](../../../../kernel/power.odin). Idle handling in [`kernel/task.odin`](../../../../kernel/task.odin) and [`kernel/clock.odin`](../../../../kernel/clock.odin).
- **Tests.** [`tools/test_grid.py`](../../../../tools/test_grid.py), [`user/init/power_test.odin`](../../../../user/init/power_test.odin).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:12` for the full list.

**Live**

- [046 · Arm the timer for the earliest required wakeup](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup)
- [078 · Require a live storage barrier before guest power changes](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes)
- [080 · Allow guest power after confirmed temporary provider retirement](../../decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement)

**Partial**

- [004 · Allocate at launch and take turns](../../decisions.md#004--allocate-at-launch-and-take-turns)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [138 · Coordinate resets across affected owners](../../decisions.md#138--coordinate-resets-across-affected-owners)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

**Design**

- [122 · Keep system updates voluntary](../../decisions.md#122--keep-system-updates-voluntary)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [HW-06 · Mobile support](../../hardware-profiles.md#accepted-choices)

<!-- /decision-index -->
