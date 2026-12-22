# Glossary

Terms as they are used in Zosimos. Where a word has a general meaning, the entry gives the specific sense here.

| Term | Meaning in Zosimos |
|---|---|
| **ABI** | The binary contract shared by the loader, kernel and programs: addresses, records, syscall numbers and status codes. Currently version 22. See [System calls](07-system-call-reference.md). |
| **Acceptance (of an offer)** | A server takes the next offer in order. ACCEPT_ENDPOINT copies it. ACCEPT_LOCAL checks an endpoint to the receiver itself without making a copy. |
| **Acceptance test** | The 16-step graphical workflow verified for v0.1.0. See [Roadmap](18-roadmap-and-limits.md#185-acceptance-test). |
| **ADR** | Architecture decision record, in [decisions.md](../design/decisions.md). |
| **Address space** | The page tables and private pages of one task. |
| **Alias (shell)** | A local name such as `@repo` created with `bind`, holding a directory grant until the shell exits. |
| **Alias (memory)** | The kernel's identity-map view of a frame that is also mapped into a user task. Read-only user pages have read-only aliases. |
| **Application index** | The `apps` member of the boot bundle, mapping public selectors to private archive keys. |
| **ATTACH** | The system call by which init gives a building child a device, display or exchange-page mapping. |
| **Backpressure** | A receiver refusing more data for now. WRITE returns WOULD_BLOCK or accepts a prefix. |
| **Binding** | A name such as `@documents` that the shell maps to a collection capability. Persistent bindings map collections to volumes by ID. |
| **Boot bundle** | `BOOT.TAR`, a flat ustar archive of boot roles, applications and data. Only init can read it. |
| **Boot role** | A program loaded by fixed archive key for a specific system job, such as `console` or `shell`. Not launchable by users. |
| **Building** | The state of a task that init has created but not yet started. |
| **[Capability](../guides/capabilities.md)** | A protected reference to a resource carrying permission for specific operations. Each task uses handles to refer to entries in its own kernel-managed table. |
| **CLOSED** | Status −8: the endpoint was revoked or its target died. Also the kind of a revoked capability (a tombstone). |
| **Collection** | A storage directory reached through a capability. |
| **Commit token** | A number chosen by a client and stored with a save, used to tell whether an uncertain save happened. |
| **Completion** | The record returned by WAIT after a child exits, faults or is stopped. |
| **Compositor** | The process (`scene`) that owns the screen endpoint, holds window surfaces, publishes frames and decides keyboard focus. |
| **Contract (reply)** | Whether an endpoint's successful reply is a value or a transferred handle. |
| **Control handle** | A capability created by CREATE that lets its holder build, start and derive endpoints to a child. Never transferable. |
| **[Delegation](06-capabilities-and-ipc.md#66-passing-capabilities)** | Giving another task access. A copied endpoint carries the same rights and remains linked to its source for revocation. |
| **Desktop supervisor** | The process (`desktop`) that sets up the window, handles named actions and replaces terminal views. |
| **Diagnostic** | Running only in a separate test or diagnostic image, not in the normal system. |
| **Display service** | The only process with the pixel mapping. Serves PRESENT. |
| **Endpoint** | A capability to call one method of one task with a fixed reply contract. |
| **Essential task** | A task whose failure halts the system: init, and the console on serial boots. |
| **Exchange page** | One 4 KiB page shared between a block driver and its filesystem provider for block data. |
| **Frame** | A physical 4 KiB page of RAM. In `kernel/task.odin` the type `Frame` means saved CPU registers instead. |
| **Freestanding** | Compiled without a hosted operating system runtime: no heap, files or threads. |
| **Generation** | A per-slot counter included in every handle so an old handle cannot reach a slot's new occupant. |
| **Grant** | A capability placed in a task, usually at launch with a name on the startup page. |
| **Grid session** | A terminal session that stores rows of cells with soft wraps. The default layout. |
| **Flow session** | A terminal session that stores paragraphs and lets each view wrap them. Diagnostic. |
| **Handle** | A task-local number naming a capability slot and its generation: `generation × 32 + slot`. |
| **Image window** | Virtual addresses `0x40000000–0x401ecfff` where a program's ELF segments are mapped. |
| **Init** | The first user program: launcher, grant distributor and supervisor. |
| **Input service** | The process (`input`) that translates keyboard events, schedules repeats and delivers text and named actions through separate grants. |
| **IPC** | Inter-process communication. A client sends a request with CALL or SUBMIT. The server uses RECEIVE and REPLY. |
| **Launcher** | Init's LAUNCH service, reached through an `os.launcher` endpoint. |
| **Method** | The 64-bit operation number stored in an endpoint and required in every call through it. |
| **Milestone (M1–M8)** | The eight stages completed for v0.1.0. |
| **Mount record** | The [private boot record](14-storage.md#148-placement-and-host-tools) with volume IDs, collection bindings and authorized data ranges. |
| **NX, W^X** | No-execute pages, and the rule that no page is both writable and executable. |
| **Offer** | An endpoint listed in a CALL for the server to accept. |
| **OVMF** | UEFI firmware for virtual machines. |
| **Provider** | A filesystem process serving one volume. |
| **Readiness** | A level a service publishes per method, observed with WAIT_ANY without consuming anything. |
| **Release watch** | A WAIT_ANY entry that becomes ready when an endpoint has no live copies derived from it. |
| **[Request handle](06-capabilities-and-ipc.md#614-waitable-operations)** | A local handle returned by SUBMIT. Its holder can wait for the result, collect it once or discard it. |
| **Revision** | A number identifying one state of a document's contents. Saves must name the revision they replace. |
| **Revocation** | Turning endpoints into tombstones: all copies of one of your methods (REVOKE), or all copies derived from one endpoint (REVOKE_DESCENDANTS). |
| **Selector** | The exact byte string used to launch an application, for example `echo`. Visible to the child as `rt.program()`. |
| **Session (storage)** | One open object in a provider, reached through its own endpoint and method. |
| **Session (terminal)** | The process that owns one terminal's text, input queue and editing state, independent of any view. |
| **Snapshot** | A frozen copy of a terminal session's rows, transferred to a view in packets. |
| **Startup page** | The read-only page with the launch data and grant names of a task. |
| **Surface** | A window's private images inside the compositor. |
| **Task** | One address space, one thread, saved CPU state and one capability table. |
| **Tombstone** | A Closed capability that keeps its slot until its holder closes it. |
| **v1, v2 (storage)** | The running on-disk format, and the accepted next format whose record codec exists. |
| **View** | The process (`reader`) that renders a terminal session's snapshot into a window. |
| **Volume ID** | A 64-bit identity stored in a volume's root, used for bindings and reopening. |
| **Wait handle** | A one-use capability to collect one child's completion. |
| **WOULD_BLOCK** | Status −9: nothing available now, wait for readiness and retry. |
| **Workspace shell** | A nested shell confined to granted directories, started with `workspace`. |

Other operating system concepts include a **pager** (a service that supplies pages on fault), a **badge** (a value attached to an endpoint to identify callers), **untyped memory** (raw memory a holder can convert into kernel objects) and **SMP** (several CPUs running in parallel). None of these exist in Zosimos today.
