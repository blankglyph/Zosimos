# Words used in the code

| Term | Meaning in Zosimos |
|---|---|
| ABI | Rules that compiled code shares, including registers, structures and return codes. |
| Address space | The set of virtual addresses and permissions available to one task. |
| Backpressure | A receiver has no capacity for more data. The console returns WOULD_BLOCK when its output queue is full. |
| Bootloader | The UEFI application that reads the OS from disk and hands the machine to the kernel. |
| [Capability](capabilities.md) | A protected reference that carries permission to use a particular resource in specific ways. For example, `echo` can write to a terminal without reading keys. |
| Completion | A child’s signed exit code or CPU fault record, delivered by a successful WAIT. |
| Console | The program responsible for reading and writing serial data. |
| Context switch | Saving one task's CPU state and restoring another's. |
| CR3 | The x86-64 register selecting the active top-level page table. |
| Delegation | Giving another holder a copy of an endpoint. The source retains its authority. |
| ELF | The executable file format used by the kernel and user programs. |
| Endpoint | A capability permitting one method on a target service with a fixed reply contract. |
| Fault | An exception caused by an instruction, such as an unauthorized memory access. |
| Frame | A physical block of RAM. In `task.odin`, the type `Frame` instead means the CPU registers saved on a trap. |
| Freestanding | Compiled to run without an existing hosted operating-system runtime. |
| Generation | A counter attached to a slot. It changes when a handle is consumed so old handles cannot access replacements. |
| Grant | Authority installed in a task. A startup label lets a program look up an original grant by name. |
| Handle | A task-local number identifying a capability slot and its generation. |
| Init | The first user program. It starts the console, supervises the shell and serves launch requests. |
| Interrupt | An event that transfers control to a CPU handler, such as a timer tick. |
| IPC | Inter-process communication. Here a client calls and a server replies. |
| Kernel | The privileged code that controls CPU time, memory protections and authority. |
| NX and W^X | NX prevents instruction execution on a page. W^X keeps writable pages separate from executable pages. |
| OVMF | UEFI firmware built for virtual machines. |
| Page and page table | A fixed-size virtual memory region and the structure that maps it to a frame. |
| Preemption | Interrupting a task so the scheduler can give another task a turn. |
| Process or task | One address space, thread, saved CPU state and capability table in this release. |
| QEMU | The emulator providing the PC, CPU, RAM, disk and serial port. |
| Readiness | A condition that can be observed without consuming it. Another client can use the available data before a retry. |
| Release watch | A wait condition that holds while a retained endpoint has no live descendants, including before its first delegation. |
| Reply contract | Whether a successful call must return an ordinary value or transfer one handle. |
| Revocation | Invalidating descendants of a held endpoint or all grants to a service method. Closing one local handle only drops that handle. |
| Ring 0 and ring 3 | The CPU privilege levels used by the kernel and user programs respectively. |
| Selector | The exact counted name a launcher supplies for an application. Init resolves it through the boot index. The child reads it with `rt.program()`. |
| Shell | The program that edits a command line, starts a command and waits for its result. |
| System call | A deliberate transfer into the kernel to request an operation. |
| Wait handle | Exclusive right to collect one child’s completion. Closing it abandons that right and leaves a running child independent. |
| UART | The serial hardware interface. QEMU connects the first UART, COM1, to your terminal. |
| UEFI | Firmware interfaces the bootloader can use before it takes over the machine. |

Other design terms include a **pager** that handles faults by supplying pages, a **badge** attached to an endpoint to identify callers, **untyped memory** that a holder can convert into kernel objects, and **SMP** for running several CPUs in parallel. These are possible extensions beyond the first shell.
