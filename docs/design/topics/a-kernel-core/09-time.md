# 9 · Time

[Design by topic](../README.md) › [A · Kernel core](README.md) · Previous: [8 · Synchronization and concurrency](08-synchronization-and-concurrency.md) · Next: [10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md)

**Status: Partial.** A monotonic clock and absolute deadlines work. Wall-clock time does not exist.

## Overview

An OS keeps two kinds of time:

- **Monotonic time** only moves forward. It drives timeouts, scheduling and animation.
- **Wall-clock time** is calendar date and time. It can jump when someone corrects it or a network time service adjusts it.

The OS also needs timers that wake tasks at the right moment, and hardware clock sources it can trust. On x86 these include the timestamp counter (TSC), the local APIC timer, the PIT, HPET and the real-time clock (RTC).

## How it works

**Clock source on Q35.** At boot, [`kernel/clock.odin`](../../../../kernel/clock.odin) calibrates the TSC and the local APIC timer against the ACPI PM timer. It measures across at least 35,795 PM ticks, about 10 ms, and reads each counter pair between two PM readings. A sample is retried when those readings are more than 50 µs apart, because a pause during calibration would skew the rate ([manual 3.10](../../../manual/03-boot.md#310-interrupt-controllers-and-timers)). Monotonic time then comes from the TSC, which keeps counting while the CPU idles.

**Clock source on PC.** The PIT ticks periodically at about 100 Hz, and time advances in 10 ms steps.

**Waiting.** WAIT_ANY accepts four kinds of timeout ([manual 5.8](../../../manual/05-tasks-scheduling-interrupts.md#58-readiness-and-timeouts)):

| Timeout | Meaning |
|---|---|
| 0 | Poll and return at once |
| −1 | Wait indefinitely |
| Relative milliseconds | Rounded to global 10 ms boundaries |
| Absolute nanoseconds | Compared against `monotonic_ns` |

**Why absolute deadlines.** A relative delay restarted after every unrelated wakeup can postpone a timer forever. Computing the remaining delay before entering the kernel leaves a gap where the caller can be preempted. An absolute deadline lets a caller choose the due time once and reuse it. The kernel checks the time as it parks the task, and no timer object is needed ([ADR 045](../../decisions.md#045--wait-for-events-until-an-absolute-deadline)). The input service uses this for key repeat.

The chart compares the two approaches. A repeat is due 450 ms after a key press, and two unrelated events arrive meanwhile:

```mermaid
gantt
    title Relative timeout versus absolute deadline
    dateFormat x
    axisFormat %L ms
    section Unrelated events
    event :ev1, 200, 210
    event :ev2, 400, 410
    section Relative 450 ms timeout
    first wait, interrupted :r1, 0, 200
    restarted, interrupted :r2, 200, 400
    restarted again :r3, 400, 850
    repeat fires 400 ms late :crit, r4, 850, 860
    section Absolute deadline at 450 ms
    one wait, reused after each wakeup :a1, 0, 450
    repeat fires on time :done, a2, 450, 460
```

**Key repeat timing.** Holding a key gives one press, a first repeat after 450 ms and then one every 40 ms until release ([ADR 044](../../decisions.md#044--schedule-key-repeat-in-the-input-service)):

```mermaid
gantt
    title Holding Backspace for 600 ms
    dateFormat x
    axisFormat %L ms
    section Key
    held down :k1, 0, 600
    section Actions delivered
    press :p0, 0, 6
    repeat :p1, 450, 456
    repeat :p2, 490, 496
    repeat :p3, 530, 536
    repeat :p4, 570, 576
```

**Arming the hardware timer.** The kernel programs the one-shot APIC timer for the earliest outstanding need and disarms it during indefinite idle ([5 · CPU scheduling](05-cpu-scheduling.md)).

## Design decisions

| Record | Choice |
|---|---|
| [ADR 045](../../decisions.md#045--wait-for-events-until-an-absolute-deadline) | One monotonic clock shared by kernel and runtime. Waits accept an absolute deadline that survives unrelated wakeups. |
| [ADR 046](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup) | Arm the timer for the earliest required wakeup. Stop it during indefinite idle on Q35. |
| [ADR 044](../../decisions.md#044--schedule-key-repeat-in-the-input-service) | Key repeat timing belongs to the input service, not to a timer service. |
| [ADR 086](../../decisions.md#086--bound-each-output-to-one-pending-presentation), [ADR 092](../../decisions.md#092--test-pacing-at-the-final-output-switch) | Schedule display work with absolute deadlines and skip missed intervals. An idle output needs no timer. Pacing remains experimental. |
| [ADR 023](../../decisions.md#023--encode-inline-v2-object-records) | Filesystem v2 records can store a modification time in signed Unix nanoseconds, gated on volume support. Access-time writes are off by default. |
| [HW-04](../../hardware-profiles.md#processor-and-platform-requirements) | Production needs a validated invariant TSC and TSC-deadline timer. Development allows a validated alternative clock. |

## Missing and open

- **Wall clock.** No calendar time, RTC driver, time zones or network time sync. [ADR 045](../../decisions.md#045--wait-for-events-until-an-absolute-deadline) places wall-clock services after the MVP.
- **Timestamps.** The v1 disk format stores none.
- **Alarms.** No general alarm or timer service.
- **Production timers.** TSC-deadline mode and invariant-TSC validation are not implemented.
- **Audio timing.** [ADR 145](../../decisions.md#145--relate-independent-audio-clocks-to-a-common-timeline) tentatively relates device sample positions to monotonic time. The existing clock does not establish synchronization between audio devices.

## Related topics

[5 · CPU scheduling](05-cpu-scheduling.md) · [14 · File systems](../c-data/14-file-systems.md) · [27 · Graphics stack](../f-user-facing/27-graphics-stack.md) · [28 · Input](../f-user-facing/28-input.md) · [40 · Processor features and topology](../b-hardware/40-processor-features-and-topology.md)

## Where to look

- **Source.** [`kernel/clock.odin`](../../../../kernel/clock.odin), [`shared/native/events.odin`](../../../../shared/native/events.odin).
- **Tests.** [`kernel/clock_test.odin`](../../../../kernel/clock_test.odin), [`kernel/events_test.odin`](../../../../kernel/events_test.odin).
- **Manual.** [Interrupt controllers and timers](../../../manual/03-boot.md#310-interrupt-controllers-and-timers), [Readiness and timeouts](../../../manual/05-tasks-scheduling-interrupts.md#58-readiness-and-timeouts).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:9` for the full list.

**Live**

- [009 · Wait for readiness outside a call](../../decisions.md#009--wait-for-readiness-outside-a-call)
- [044 · Schedule key repeat in the input service](../../decisions.md#044--schedule-key-repeat-in-the-input-service)
- [045 · Wait for events until an absolute deadline](../../decisions.md#045--wait-for-events-until-an-absolute-deadline)
- [046 · Arm the timer for the earliest required wakeup](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup)
- [047 · Allow one early rotation per quantum](../../decisions.md#047--allow-one-early-rotation-per-quantum)
- [048 · Preserve the CPU allowance across blocking](../../decisions.md#048--preserve-the-cpu-allowance-across-blocking)
- [049 · Charge system calls to the calling task](../../decisions.md#049--charge-system-calls-to-the-calling-task)
- [059 · Sample queued key releases before repeating](../../decisions.md#059--sample-queued-key-releases-before-repeating)
- [086 · Bound each output to one pending presentation](../../decisions.md#086--bound-each-output-to-one-pending-presentation)
- [102 · Bound latest-ready presentation on the host](../../decisions.md#102--bound-latest-ready-presentation-on-the-host)

**Partial**

- [089 · Verify presentation by displayed content](../../decisions.md#089--verify-presentation-by-displayed-content)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [161 · Let the scene controller collect pending targeting questions](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions)
- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [HW-01 · Modern hardware](../../hardware-profiles.md#accepted-choices)
- [HW-04 · Processor system features](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [023 · Encode inline v2 object records](../../decisions.md#023--encode-inline-v2-object-records)
- [092 · Test pacing at the final output switch](../../decisions.md#092--test-pacing-at-the-final-output-switch)
- [093 · Trace host delivery by content](../../decisions.md#093--trace-host-delivery-by-content)
- [097 · Trace the installed workload on the host](../../decisions.md#097--trace-the-installed-workload-on-the-host)
- [099 · Screen host Vulkan before interactive qualification](../../decisions.md#099--screen-host-vulkan-before-interactive-qualification)
- [100 · Qualify per-output timing before pacing](../../decisions.md#100--qualify-per-output-timing-before-pacing)
- [101 · Select ready windows before staging](../../decisions.md#101--select-ready-windows-before-staging)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)

**Tentative**

- [143 · Protect time-sensitive audio with bounded CPU reservations](../../decisions.md#143--protect-time-sensitive-audio-with-bounded-cpu-reservations)
- [145 · Relate independent audio clocks to a common timeline](../../decisions.md#145--relate-independent-audio-clocks-to-a-common-timeline)

<!-- /decision-index -->
