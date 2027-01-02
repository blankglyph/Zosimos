# 5 · Tasks, scheduling and interrupts

A **process** owns resources such as memory and handles. A **thread** is a stream of instructions with its own stack and saved registers. In Zosimos each process has one thread, so the kernel schedules the whole **task**. There are 32 task slots, each with a 32-slot capability table.

The guest uses one CPU. Two commands can make progress concurrently by taking turns. While a shell waits for its child, the scheduler can run the child or serve another terminal. If a program keeps computing without waiting, a timer interrupt gives the scheduler a chance to switch tasks. This is **preemption**. Running two tasks in parallel would require more than one active CPU.

Source: [`kernel/task.odin`](../../kernel/task.odin), [`kernel/syscall.odin`](../../kernel/syscall.odin), [`kernel/events.odin`](../../kernel/events.odin), [`kernel/clock.odin`](../../kernel/clock.odin), [`arch/x86_64/cpu.asm`](../../arch/x86_64/cpu.asm).

## 5.1 The task record

| Field | Purpose |
|---|---|
| `fx` | 512-byte `fxsave` area for x87 and SSE state saved on entry from user space |
| `frame` | General registers, vector, error code and the `iretq` frame (RIP, CS, RFLAGS, RSP, SS) |
| `space` | The address space, starting with four private page-table frames |
| `state` | One of the states below |
| `caps`, `generations` | The capability table and one generation counter per slot (see [Capabilities](06-capabilities-and-ipc.md#61-handles)) |
| `peer`, `caller` | The server a blocked caller waits on, or the child a waiter waits for; the client whose call a server has accepted |
| `request`, `extra` | A [waitable submission](../code/abi.md#waitable-requests) with a protected message, peer, guard and result, plus capacity for a second record for another server |
| `abandoned` | An accepted caller died or cancelled. The server can consume the late reply without transferring a handle. |
| `last_ticket`, `call_ticket` | Last ticket issued for incoming calls and the task’s own place in another receiver’s queue. Zero means no outgoing ticket. |
| `reply_slot`, `call_slot`, `offers`, `offer_count` | State of an outstanding CALL |
| `startup_slots` | Bit mask of slots that still hold their original startup grant |
| `irq_slot` | Slot reserved for a device interrupt handle until activation |
| `budget` | CPU time remaining in the current scheduling turn and rotation state |
| `critical` | An essential task. Its exit or fault halts the system. |
| `completion` | The exit or fault record, kept after exit until collected |
| `preemptions` | Count of exhausted CPU turns, readable by the task itself |
| `label` | Up to 32 bytes used in diagnostics |
| `events` | Published readiness levels and the state of a pending WAIT_ANY |

## 5.2 Task states

```mermaid
stateDiagram-v2
    [*] --> Free
    Free --> Building: CREATE
    Building --> Free: ABORT / close control
    Building --> Ready: START
    Ready --> Calling: CALL
    Calling --> Ready: reply, peer lost, call revoked
    Ready --> Receiving: RECEIVE (nothing pending)
    Receiving --> Ready: a client calls
    Ready --> Watching: WAIT_ANY (nothing ready, timeout ≠ 0)
    Watching --> Ready: readiness, release, closure, expiry
    Ready --> Sleeping: SLEEP_TICK
    Sleeping --> Ready: next 10 ms boundary
    Ready --> Waiting: WAIT (child still running)
    Waiting --> Ready: child exits or faults
    Ready --> Stopping: terminate a task with growth
    Stopping --> Ready: teardown complete
    Ready --> Draining: exit with private growth
    Draining --> Exited: final retirement
    Ready --> Exited: EXIT or fault without growth
    Exited --> Free: status collected or abandoned
```

| State | Meaning |
|---|---|
| Free | Unused record. |
| Building | Created by init, being populated with pages and grants. Never runs. |
| Ready | Runnable. An unfinished private memory operation runs kernel steps in place of the single application thread. |
| Draining | The task has stopped. The scheduler finishes sparse private cleanup without returning to user mode. |
| Stopping | A termination caller waits for the exact target's cleanup before receiving success. |
| Calling | Blocked in CALL until the server replies, the server dies or the queued call is revoked. |
| Receiving | Blocked in RECEIVE until a client calls. |
| Watching | Blocked in WAIT_ANY. |
| Sleeping | Blocked until the next global 10 ms boundary. |
| Waiting | Blocked in WAIT for a child. |
| Exited | Dead. Its memory and capabilities are gone. Only the completion record remains, kept while someone holds a control or wait handle for it. |

## 5.3 Constructing a task

Only a holder of the `FACTORY` capability can create tasks, and only init holds it. Every other program asks init to launch a program for it (see [Init](09-init-and-supervision.md#95-the-launch-protocol)).

```mermaid
sequenceDiagram
    participant I as init
    participant K as Kernel
    I->>K: CREATE(factory) → control handle (child Building)
    loop each image page
        I->>I: stage page at abi.BUFFER
        I->>K: MAP(control, address, flags)
    end
    I->>K: GRANT / GRANT_COPY / ATTACH (fill child slots)
    I->>I: write abi.Startup at abi.BUFFER
    I->>K: START(control, entry, essential, private_pages)
    Note over K: child Ready
    I->>K: MAKE_WAIT(control) → one-use wait handle
```

| Step | Kernel checks |
|---|---|
| CREATE | Caller holds Factory, has a free handle slot, a free task record exists and four frames are available. |
| MAP | Target is Building. Address is page aligned inside the image window and not yet mapped. Flags are R, RW or RX. A frame is available. |
| GRANT, GRANT_COPY | Target slot is above 1 and empty. The source is acceptable (see [6.5](06-capabilities-and-ipc.md#65-creating-endpoints)). |
| ATTACH | Caller is init and the target is Building. |
| START | Entry point lies inside the image window on a present, executable page. Startup version matches. Label and data lengths fit. There is space for the stack, buffer, startup and any authorized private pages and tables. |
| ABORT | Target is Building. The partial address space is destroyed and the control handle consumed. |

When START succeeds, the kernel prepares the child in this order.

1. Copy the startup record into the child’s read-only page. Set the approved private page count and supply display geometry only to the display owner.
2. Map the private region if granted.
3. Record the original grant slots (`startup_slots`) so a name cannot resolve to a later occupant of the slot.
4. Install the child’s own receive capability in slot 1.
5. Set `RIP` to the entry point, `RSP` to `0x401fdff8`, `CS` to `0x23`, `SS` to `0x1b` and `RFLAGS` to `0x202` (interrupts enabled). Clear the other general registers and initialize the x87 control word (`0x037f`) and MXCSR (`0x1f80`).
6. Mark the task Ready and apply the caller’s essential flag.

A program's entry point is `user_main :: proc "c" () -> !`. It must never return. It ends with EXIT.

## 5.4 Scheduling

The scheduler uses equal-priority round robin over 32 task slots with [bounded synchronous handoffs](#synchronous-handoffs) on Q35.

- `dispatch(rotate)` scans the slots in a circle starting from the current task (or the next one when `rotate` is true) and selects the first Ready or Draining task. A pending private operation runs a kernel step in its owner's turn.
- Before selecting a task the scheduler [checks all watches and sleepers](#58-readiness-and-timeouts). It records the earliest remaining deadline.
- A task has a 375 µs allowance on Q35 and 10 ms on PC. Exhaustion rotates the queue. A newly expired absolute wait can also trigger one early rotation per quantum. Both apply to a Draining task too. A direct handoff requires a Ready service.
- System calls charge the caller until completion or parking. Blocking preserves any unused balance. At each private memory step the kernel checks for interrupts. A PC timer tick in this window counts toward the interrupted task's allowance, including during teardown. Q35 uses the time sampled before servicing the interrupt.
- If no task is Ready or Draining, `idle` enables interrupts and halts until one arrives. A real IRQ returns its vector for service and another scan. A spurious wake alone repeats the wait.

There are no priorities, no priority donation through IPC and no scheduling classes. A server that never replies stalls its callers. Scheduling is best effort and single-CPU. Kernel handlers run with interrupts masked on one shared 64 KiB ring 0 stack. Multicore support needs per-CPU stacks, locking and TLB shootdown first (see [Roadmap](18-roadmap-and-limits.md)).

**Server queue order.** A task blocked in RECEIVE accepts a call immediately. Otherwise the [oldest eligible request](../design/decisions.md#057--accept-the-oldest-eligible-call-first) across the server’s methods wins. Readiness checks and Q35 handoff decisions use the same order and leave the request queued.

### Synchronous handoffs

[ADR 053](../design/decisions.md#053--bound-direct-handoffs-during-synchronous-calls) selects shorter turns by hardware profile. A blocking CALL may let the eligible service run next. Its REPLY may return execution directly to the waiting caller. Each task keeps its own CPU balance and early-rotation flag. The scheduler saves the ordinary scan position and bounds the whole exchange, including nested calls, with one elapsed-time limit. A deadline waking a waiter ends the preference. The Q35 implementation caps the full chain at 1 ms. PC uses ordinary rotation. Programs continue to use ordinary service handles and must allow for a peer that never replies.

### Application and job accounting

The scheduler currently gives turns to individual tasks. The [private growth account](04-memory.md#growth-and-memory-pressure) lasts through teardown of one running application. Reusing a slot cannot inherit that identity. [ADR 171](../design/decisions.md#171--account-for-work-in-hierarchical-resource-groups) defines the intended hierarchy. Resource groups divide the user's capacity. Desktop applications get a group and a default job automatically. A trusted manager can instead group work by project or service.

For example, a compiler running two builds could use sixteen workers for one and four for the other. Under desktop defaults both builds would share the compiler's allocation. With independent project groups each build would charge its own project, including its linker and test processes. In both cases extra workers create no additional claim against a video export.

[ADR 173](../design/decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference) calls for equal shares by default among eligible peers at each level, accounting for CPU time actually used. A trusted response such as displaying a typed letter could run earlier within its normal share. Holding a key would not renew that preference indefinitely. Once the allowance runs out, ordinary fair scheduling resumes. This policy has yet to be implemented or compared with plain fair sharing.

### Multicore placement

[ADR 174](../design/decisions.md#174--balance-work-automatically-with-soft-cpu-affinity) calls for automatic placement with **soft affinity**. If two cores can start a task about as soon, the scheduler would prefer one where the task may still have data in cache. A delay on that core can outweigh the preference. The application can leave placement to the OS.

All workers draw on the same application allocation across CPUs. A move preserves the task's remaining allowance and processor state. The current paired guest still runs on one CPU. The [v0.2.0 exercise](18-roadmap-and-limits.md#multicore-and-multiple-displays) requires concurrent execution and migration as well as this single-CPU control.

### Timing guarantees

Under [ADR 178](../design/decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately), **best effort** remains the default. **Protected real-time** reserves specified resources at agreed intervals. **Verified hard real-time** requires a separately established worst-case delay across the entire path under stated conditions. The current system offers only best effort.

For example, a game can request recurring service for audio while its asset build uses ordinary capacity. The audio reservation can cover CPU time and resident buffers without promising when the player will hear a sound. A guarantee from an input event to audible output would also have to cover every intervening stage and the output device.

## 5.5 Switching tasks

[`resume`](../../arch/x86_64/cpu.asm) restores a task:

1. Load the task's CR3 if it differs from the current one.
2. `fxrstor64` the floating-point and SSE state.
3. Pop the general registers from the saved frame.
4. `iretq`, which restores RIP, CS, RFLAGS, RSP and SS and returns to ring 3.

The kernel saves floating-point state on entry from user space and restores it when resuming a task. AVX and other extended state are not supported yet (the [processor requirements](../design/hardware-profiles.md#processor-and-platform-requirements) specify XSAVE).

## 5.6 Traps and interrupts

Two privileged [x86 stubs](../../arch/x86_64/cpu.asm#L143) return directly. Vector 39 is the primary PIC fallback with IRQ7 masked. Vector 255 is the configured local APIC spurious vector. Each increments its own counter and executes `iretq`. Neither issues an acknowledgement, changes an alarm, advances the legacy clock or enters the scheduler. From user mode a software attempt to invoke these gates still faults. From idle or the boot probe a spurious return leaves RAX zero. A genuine IRQ can still supply a vector.

Keep the IRQ2 cascade masked. A spurious interrupt from the secondary PIC would require acknowledging the primary controller. The [runtime mask helper](../../kernel/clock.odin) accepts only the host notice and serial lines.

The remaining stubs provide a normalized error code and vector number, then jump to `trap_entry`:

1. **Kernel interrupts.** A timer or device interrupt (32, 35, 36, 48–55) from ring 0 can occur during `idle` or the [paired boot timer check](03-boot.md#310-interrupt-controllers-and-timers). The stub [clears IF in the saved flags](../../arch/x86_64/cpu.asm) before returning the vector in RAX. This keeps a second interrupt from overwriting it. User flags are unchanged.
2. **Everything else.** Push the general registers, align the stack, `fxsave64` and call [`trap`](../../kernel/task.odin) with pointers to both.

`trap` then:

| Condition | Action |
|---|---|
| Exception in ring 0 | On paired Q35, report D7 to the [launcher](03-boot.md#310-interrupt-controllers-and-timers) first. Print `kernel exception vector=… rip=… error=… cr2=…` and halt. A kernel bug is fatal. |
| Vector 32, 35, 36 or 48–55 from ring 3 | Save the task's state, service the interrupt and dispatch. Device interrupts rotate. Timer interrupts recheck budgets and deadlines. |
| Vector 128 (`int 0x80`) | Save the state, run the system call, put the result in RAX and dispatch. |
| Any other vector from ring 3 | A **fault**: finish the task with a fault completion. |

Servicing an interrupt:

- **Device interrupts (48–55)** mark the device's interrupt pending and acknowledge the local APIC. The owning driver observes it with WAIT_ANY.
- **Timer (32)** advances the PIT clock on PC or acknowledges the fired one-shot alarm on Q35. The scheduler checks the elapsed clock before waking any task.
- **Host window (35)** signals a [private input notice](../../kernel/host_notice.odin) on paired Q35. The current owner can wait for it independently of the keyboard and tablet queues.
- **COM1 interrupts (36)** mark the serial interrupt pending. IRQ4 is masked at the PIC from boot until the console first calls REARM_SERIAL. The console clears the pending flag with the same call and controls further interrupts through the UART's own interrupt-enable register while it drains the device.
- PIC interrupts are acknowledged with an end-of-interrupt to the master PIC.

## 5.7 System call entry

The user stub [`invoke`](../../arch/x86_64/syscall.asm) moves the call number to RAX and up to four arguments to RDI, RSI, RDX and RCX, then executes `int 0x80`. The kernel reads those registers from the saved frame, runs the call and writes the signed result back to RAX. All other registers are restored as they were. See [System call reference](07-system-call-reference.md).

## 5.8 Readiness and timeouts

WAIT_ANY stores the watch set and one due time for a parked task. Relative waits count global 10 ms boundaries. SLEEP_TICK wakes on the next boundary. Zero milliseconds polls and −1 waits indefinitely. An absolute wait compares a nonnegative deadline against MONOTONIC_NS, even when the deadline is zero.

On Q35 the timestamp counter measures elapsed time while the APIC timer is stopped. Dispatch rechecks the earliest pending deadline and the selected task’s remaining CPU time. An early alarm alone cannot advance a sleeper. The PC fallback uses PIT ticks for both timekeeping and preemption.

### Accepted timing changes for M2

[ADR 045](../design/decisions.md#045--wait-for-events-until-an-absolute-deadline) adds absolute monotonic deadlines with independent readiness and expiry reporting. [ADR 046](../design/decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup) selects a one-shot timer for the earliest required wakeup. An early interrupt must preserve the running task’s unused quantum and leave unrelated tick sleepers alone.

[ADR 047](../design/decisions.md#047--allow-one-early-rotation-per-quantum) allows one early rotation per running task’s quantum when a deadline wakes another task. A Q35 worker rotated after 100 µs keeps 275 µs and resumes with its opportunity already used. Further expirations still wake waiters. Normal round-robin order determines who runs next.

[ADR 048](../design/decisions.md#048--preserve-the-cpu-allowance-across-blocking) keeps both the balance and the flag across sleep, input waits and service calls. A Q35 editor that has used 300 µs and its early rotation resumes with 75 µs and the flag still set, however long the reply took. The service uses its own allowance. After exhaustion the editor gets 375 µs and a fresh opportunity on its next ordinary turn.

[ADR 049](../design/decisions.md#049--charge-system-calls-to-the-calling-task) charges the task for user execution and its direct system calls, including rejected requests and the work of blocking. Interrupt service after the entry sample, scheduler scans and idle are excluded. Low-level entry and exit work outside the samples and a direct spurious return during user execution count toward the running interval. A call that exhausts the allowance finishes safely before ordinary rotation. For example, on Q35, 200 µs of user code plus 25 µs of direct work leave 150 µs even if a device handler takes another 50 µs.

On normal exit or a user fault, the running task pays through preparation, then rotates. Any private cleanup spends the remaining allowance and retains the early-rotation flag. Discard both at final retirement. A caller stopping a different task pays for its own request and spends no CPU while waiting. PC observes only serviced 10 ms ticks. An exit between ticks can have a measured cost of zero.

The [wait and deadline tests](../../kernel/events_test.odin) cover the clock, deadlines and [per-endpoint closure](06-capabilities-and-ipc.md#69-readiness-and-waiting). The [two-worker trace](../../tools/test_contention.py) distinguishes a deadline becoming due, the scheduler observing it and the task getting CPU time. An editor can then compare those times with the delay before its ordinary read returns. Rendering can take longer still when each display call blocks.

## 5.9 Faults

A CPU exception in ring 3 ends the task. The kernel records a fault completion:

| Field | Value |
|---|---|
| `kind` | `Faulted` |
| `fault.vector` | The exception vector, for example 14 for a page fault or 3 for a breakpoint |
| `fault.error_code` | The CPU error code, zero if the vector has none |
| `fault.instruction_pointer` | The faulting RIP |
| `fault.address` | CR2, **only** for page faults. Other vectors leave zero, because CR2 could still describe another task's fault. |

For an essential task the kernel also prints `user exception vector=… rip=… error=…` (and `cr2=` for page faults) before halting.

## 5.10 Exit and reclamation

EXIT and faults go through `finish`. [TERMINATE](../code/abi.md#managed-commands) checks a separate grant and refuses essential tasks and self-termination. It joins the same `retire_task` path with the caller’s page tables still active.

1. If the task is essential, report BB on paired Q35, print `essential service failed: LABEL` and halt.
2. On local exit switch to the kernel page tables. In both cases detach any device the task owned: disable bus mastering and memory decoding, disable its interrupt and clear ownership.
3. Destroy the address space (see [Memory](04-memory.md#48-building-and-tearing-down-an-address-space)).
4. Close every capability the task held. Closing control or wait handles of children follows the normal [close rules](06-capabilities-and-ipc.md#68-closing-handles).
5. Mark the task Exited with its completion and notify peers:
   - A task blocked in **WAIT** on it receives the completion record and wakes with 0.
   - A task blocked in **CALL** to it wakes with CLOSED.
   - A server that accepted a call from it must still reply once. REPLY returns ABANDONED and leaves the transfer with the server.
   - Every endpoint and task access grant targeting it becomes **Closed**.
6. If any task still holds a control or wait handle for it, keep the record for later collection. Otherwise free the slot immediately.

### Completion records

An admitted WAIT consumes a one-use wait handle and returns a status separately from the child’s result.

| Outcome | WAIT returns | Record at `BUFFER + 4048` |
|---|---|---|
| The child called EXIT(code) | 0 | `Exited` with the exact signed 64-bit code |
| The child faulted | 0 | `Faulted` with vector, error code, RIP and page-fault address |
| A holder of TERMINATE stopped the child | 0 | `Terminated` with remaining fields zero |
| [Circular wait](../design/decisions.md#058--reject-the-operation-that-would-close-a-circular-wait) | DEADLOCK, handle retained | Zeroed record of kind `None` |
| Wrong, closed or already consumed handle | DENIED | Zeroed record of kind `None` |

If the child has already exited, WAIT returns immediately and frees its record. Otherwise, once admitted, the caller blocks in Waiting. Closing a wait handle abandons the result and leaves a running child running. If the holder of a wait or control handle exits, the child continues independently. There is no separate reaper process.

### Essential tasks

Init is always essential. On a serial boot init also starts the console as essential. The graphical boot has no console, so only init is essential there. MAKE_WAIT refuses essential targets because their completion can never be observed.

Only a holder of the [termination right](../design/decisions.md#063--limit-process-control-to-authorized-commands) can stop an ordinary task. A wait handle alone allows collection only.

## 5.11 Limits

| Resource | Limit |
|---|---|
| Tasks, including init | 32 |
| Threads per task | 1 |
| Capability slots per task | 32, of which slot 0 is unused and slot 1 is the task's own receive capability |
| CPUs | 1 |
| Quantum | PC 10 ms, Q35 375 µs |
| Stack | 64 KiB |
