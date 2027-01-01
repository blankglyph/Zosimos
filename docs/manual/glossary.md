# Glossary

Terms as they are used in Zosimos. Where a word has a general meaning, the entry gives the specific sense here.

| Term | Meaning in Zosimos |
|---|---|
| **ABI** | Application binary interface. Compiled components must agree on registers, record layouts and operation numbers. The [native ABI](07-system-call-reference.md) is version 22. The loader handoff, private startup records and service protocols have their own versions. |
| **Acceptance (of an offer)** | A server takes the next offer in order. ACCEPT_ENDPOINT copies it. ACCEPT_LOCAL checks an endpoint to the receiver itself without making a copy. |
| **Acceptance test** | The 16-step graphical workflow verified for v0.1.0. See [Roadmap](18-roadmap-and-limits.md#185-acceptance-test). |
| **ADR** | Architecture decision record, in [decisions.md](../design/decisions.md). |
| **Address space** | The virtual addresses available to a task, what they map to and the permissions on each mapping. |
| **Alias (shell)** | A local name such as `@repo` created with `bind`, holding a directory grant until the shell exits. |
| **Alias (memory)** | The kernel's direct-map view of a frame that is also mapped into a user task. Read-only user pages have read-only aliases. |
| **Application index** | The `apps` member of the boot bundle, mapping public selectors to private archive keys. |
| **ATTACH** | The system call by which init gives a building child a device, display or exchange-page mapping. |
| **Backpressure** | A receiver refusing more data for now. WRITE returns WOULD_BLOCK or accepts a prefix. |
| **Binding** | A name such as `@documents` that the shell maps to a collection capability. Persistent bindings map collections to volumes by ID. |
| **Boot bundle** | `BOOT.TAR`, a flat ustar archive of boot roles, applications and data. Only init receives the archive mapping in user space. |
| **Boot role** | A program loaded by fixed archive key for a specific system job, such as `console` or `shell`. Not launchable by users. |
| **Building** | The state of a task that init has created but not yet started. |
| **[Capability](../guides/capabilities.md)** | A protected reference to a resource carrying permission for specific operations. Each task uses handles to refer to entries in its own kernel-managed table. |
| **CLOSED** | Status −8: the endpoint was revoked or its target died. Also the kind of a revoked capability (a tombstone). |
| **Collection** | A storage directory reached through a capability. |
| **Commit token** | Identifies a save attempt. The client supplies it for Begin. For a durable Begin_Save the provider issues it. Checking the latest token and revision can [resolve a lost reply](14-storage.md#147-lost-replies-and-commit-tokens). |
| **Completion** | The record returned by WAIT after a child exits, faults or is stopped. |
| **Compositor** | The process (`scene`) that owns the screen endpoint, holds window surfaces, publishes frames and decides keyboard focus. |
| **Contract (reply)** | Whether an endpoint's successful reply is a value or a transferred handle. |
| **Control handle** | A capability created by CREATE that lets its holder build, start and derive endpoints to a child. Never transferable. |
| **[Delegation](06-capabilities-and-ipc.md#66-passing-capabilities)** | Giving another task access. A copied endpoint carries the same rights and remains linked to its source for revocation. |
| **Desktop supervisor** | The process (`desktop`) that manages terminal views, handles named actions and keeps a [layout checkpoint](../design/decisions.md#129--checkpoint-the-layout-that-reached-the-display) for scene recovery. |
| **Diagnostic** | Running only in a separate test or diagnostic image, not in the normal system. |
| **Display service** | The process that owns the scanout mapping and serves PRESENT. |
| **DMA** | Direct memory access. A device reads or writes RAM without the CPU copying each byte. A task’s page permissions alone do not restrict these transfers. |
| **Driver** | Software that translates requests into commands for a device and handles completion. Most Zosimos drivers run as user processes. |
| **Durable** | A save the provider has committed to persistent storage and confirmed through the device’s flush operations. This depends on the device honoring its contract. |
| **Endpoint** | A capability to call one method of one task with a fixed reply contract. |
| **Essential task** | A task whose failure halts the system: init, and the console on serial boots. |
| **Exchange page** | One 4 KiB page shared between a block driver and its filesystem provider for block data. |
| **Fatal stop** | A kernel panic, kernel exception or essential service failure that ends the session. The paired launcher [warns about it](../guides/getting-started.md#if-zosimos-stops-while-you-are-working) from the host. |
| **Frame** | A physical 4 KiB page of RAM. In `kernel/task.odin` the type `Frame` means saved CPU registers instead. |
| **Freestanding** | Built without assuming a host OS or its standard runtime. A program uses the services available in its own environment. |
| **Generation** | A per-slot counter included in every handle so an old handle cannot reach a slot's new occupant. |
| **Grant** | A capability placed in a task, usually at launch with a name on the startup page. |
| **Floating window** | A window with its own position and size that can overlap another. The [current paired desktop](../guides/desktop.md) supports two such terminal windows and one [window application](08-native-runtime-and-apps.md#installed-window-applications). |
| **Grid session** | A terminal session that stores rows of cells with soft wraps. The default layout. |
| **Flow session** | A terminal session that stores paragraphs and lets each view wrap them. Diagnostic. |
| **Handle** | A task-local number naming a capability slot and its generation: `generation × 32 + slot`. |
| **Host and guest** | The host runs the virtual machine. Zosimos runs inside it as the guest. Each has its own processes, files and device interfaces. |
| **Image window** | Virtual addresses `0x40000000–0x401ecfff` where a program's ELF segments are mapped. |
| **Init** | The first user program: launcher, grant distributor and supervisor. |
| **Input service** | The process (`input`) that translates keyboard events, schedules repeats and delivers text and named actions through separate grants. |
| **IOMMU** | A hardware unit that translates and restricts device memory accesses. The current VM profile relies on trusted DMA drivers. |
| **IPC** | Inter-process communication. A client sends a request with CALL or SUBMIT. The server uses RECEIVE and REPLY. |
| **KVM** | The Linux virtualization facility that lets QEMU run guest code using hardware virtualization. |
| **Launcher** | Init's LAUNCH service, reached through an `os.launcher` endpoint. |
| **Method** | The 64-bit operation number stored in an endpoint and required in every call through it. |
| **Microkernel** | An OS design that keeps a small set of mechanisms privileged and moves services into separate processes. [Zosimos](01-introduction.md#13-design-in-one-page) follows this approach. |
| **Milestone (M1–M8)** | The eight stages completed for v0.1.0. |
| **Mount record** | The [private boot record](14-storage.md#boot-record-and-host-tools) describing expected drives, volume IDs, authorized data ranges and collection bindings. |
| **NX, W^X** | No-execute pages, and the rule that no page is both writable and executable. |
| **Offer** | An endpoint listed in a CALL for the server to accept. |
| **OVMF** | UEFI firmware for virtual machines. |
| **Page** | A unit of virtual memory. Zosimos maps ordinary user pages in 4 KiB units. A page table associates each mapped page with a physical frame and access permissions. |
| **Paired display** | The Virtio-GPU path that alternates between two scanout images. [Workspace pairing](../guides/storage.md#workspace-files-and-recovery) separately associates a virtual drive with a host file. |
| **Provider** | A filesystem process serving one volume. |
| **Q35** | The virtual PC chipset model used by the graphical QEMU profile. It includes PCI Express device discovery. |
| **Readiness** | A level a service publishes per method, observed with WAIT_ANY without consuming anything. |
| **Release watch** | A WAIT_ANY entry that becomes ready when an endpoint has no live copies derived from it. |
| **[Request handle](06-capabilities-and-ipc.md#614-waitable-operations)** | A local handle returned by SUBMIT. Its holder can wait for the result, collect it once or discard it. |
| **Renderer** | On the floating desktop, a [worker](../../user/compositor/worker.odin) that combines the scene’s layers and stages the result. The compositor controls the visible switch. |
| **Revision** | A number identifying one state of a document's contents. Saves must name the revision they replace. |
| **Revocation** | Turning endpoints into tombstones: all copies of one of your methods (REVOKE), or all copies derived from one endpoint (REVOKE_DESCENDANTS). |
| **Scheduler** | The kernel code that chooses which ready task runs next on the CPU. |
| **Selector** | The exact byte string used to launch an application, for example `echo`. Visible to the child as `rt.program()`. |
| **Serial console** | A service that exchanges bytes through the emulated COM1 port. On the serial boot QEMU connects that port to the host terminal. |
| **Scrollback** | Earlier output retained by a terminal session. The [live command](../design/decisions.md#163--keep-the-live-command-visible-during-scrollback) stays visible while you read it. Clearing the terminal discards this history. |
| **Session (storage)** | One open object in a provider, reached through its own endpoint and method. |
| **Session (terminal)** | The process that owns one terminal's text, input queue and editing state, independent of any view. |
| **Snapshot** | A frozen copy of a terminal session's rows, transferred to a view in packets. |
| **Spurious interrupt** | An interrupt controller vector with no device event behind it. The kernel counts vectors 39 and 255 and [preserves the interrupted work](05-tasks-scheduling-interrupts.md#56-traps-and-interrupts). |
| **Start menu** | The menu behind **☿** on the floating desktop. It can shut down Zosimos. |
| **Startup page** | The read-only page with the launch data and grant names of a task. |
| **Surface** | A window’s image storage. On the paired desktop the view draws into a working image and the compositor retains the accepted image. |
| **Task** | One address space, one thread, saved CPU state and one capability table. |
| **TCG** | QEMU’s software translation engine. It runs the VM without requiring KVM. |
| **Thread** | One sequence of instructions, with a stack and register state. Each Zosimos task has one thread. |
| **Tombstone** | A Closed capability that keeps its slot until its holder closes it. |
| **v1, v2 (storage)** | The running on-disk format, and the accepted next format whose record codec exists. |
| **Task strip** | The [desktop controls](../guides/desktop.md) that show attached windows and let you retrieve a minimized terminal. A closed view must be reopened. |
| **View** | The process (`reader`) that renders a terminal session's snapshot into a window. |
| **Volatile** | Kept in memory for this boot. A successful save to `@temporary` is lost on reboot. |
| **Volume ID** | A 64-bit identity stored in a volume's root, used for bindings and reopening. |
| **Wait handle** | A one-use capability to collect one child's completion. |
| **WOULD_BLOCK** | Status −9: nothing available now, wait for readiness and retry. |
| **Window application** | An installed program that draws its own window beside the terminals. The desktop starts it, and it can use only a file the user selects. |
| **Workspace shell** | A nested shell confined to granted directories, started with `workspace`. |

Other operating system concepts include a **pager** (a service that supplies pages on fault), a **badge** (a value attached to an endpoint to identify callers), **untyped memory** (raw memory a holder can convert into kernel objects) and **SMP** (several CPUs running in parallel). None of these exist in Zosimos today.
