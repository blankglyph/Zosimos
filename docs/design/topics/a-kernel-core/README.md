# A · Kernel core

[Design by topic](../README.md) · Next group: [B · Hardware](../b-hardware/README.md)

What runs underneath every program: how the kernel is structured, how the machine starts, how tasks run and share the CPU and memory, and how they communicate. Statuses use the [legend in the topic index](../README.md#status-labels).

| # | Topic | Status | In brief |
|---|---|---|---|
| 1 | [Kernel architecture](01-kernel-architecture.md) | Implemented | Capability microkernel. Only privileged mechanisms in the kernel. |
| 2 | [Boot and startup](02-boot-and-startup.md) | Partial | UEFI loader, init and guest power controls work on Q35. |
| 3 | [Interrupts, exceptions and system calls](03-interrupts-exceptions-and-system-calls.md) | Partial | `int 0x80` system calls on one CPU. No SYSCALL path, x2APIC or interrupt remapping. |
| 4 | [Processes and threads](04-processes-and-threads.md) | Partial | 32 single-threaded tasks. No multithreading or background jobs. |
| 5 | [CPU scheduling](05-cpu-scheduling.md) | Partial | Equal-priority round robin with careful accounting. No priorities or multicore. |
| 6 | [Memory management](06-memory-management.md) | Partial | Eager private address spaces with W^X. No paging to disk, shared memory or heap. |
| 7 | [Inter-process communication](07-inter-process-communication.md) | Implemented | Synchronous calls, readiness and revocable delegation. Async submission limited. |
| 8 | [Synchronization and concurrency](08-synchronization-and-concurrency.md) | Partial | Single CPU masks interrupts. Multicore locking rules accepted, not built. |
| 9 | [Time](09-time.md) | Partial | Monotonic clock and absolute deadlines. No wall-clock time. |
