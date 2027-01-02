# 15 · Security model

A program that can print a document may still have no way to save changes, open a second document or read the keyboard. Zosimos separates these permissions. The kernel checks which operations a task may request. Services enforce what those requests mean for specific files, devices and sessions.

The project rule is to favour correct isolation over every other property and never to simplify away an isolation check ([project policy](../design/decisions.md#project-policy)).

## 15.1 Goals

1. **Memory isolation.** Ordinary applications cannot read or write another task's private memory or the kernel's.
2. **No ambient authority.** A task uses its own [capability table](06-capabilities-and-ipc.md#61-handles) to reach services. A name, a number or a path alone grants no access.
3. **Least authority at launch.** Give each program only the [external grants its job requires](../guides/capabilities.md#names-and-authority).
4. **Revocable delegation.** A grantor can revoke what it delegated, branch by branch, without disturbing other holders.
5. **Contained failure.** An ordinary task's fault leaves other tasks running. Callers can detect endpoint loss and wait owners can collect a structured completion. Work already accepted by a service may still take effect.
6. **Unforgeable authority in IPC.** A caller cannot create a grant by guessing a method or sending a handle number as data. A trusted issuer must select the right provider. [Matching methods and contracts alone](06-capabilities-and-ipc.md#615-related-session-grants) cannot establish who issued an endpoint.

## 15.2 Trusted base

The prototype trusts more than the long-term design will.

| Component | Why it is trusted today |
|---|---|
| Host and VM launcher | Supply the machine, choose the images and report virtual drive identities. [Workspace checks](14-storage.md#148-placement-and-host-tools) rely on the host. |
| Firmware, boot media, loader | No authenticated boot. The CRC32 on the bundle detects accidents, not attacks. |
| Kernel | Runs in ring 0. Single CPU, shared kernel stack. |
| Init | Holds Factory and port delegation, attaches devices, constructs children and distributes their initial grants. |
| Console (serial boots) | Has COM1 port access and sees all serial terminal traffic. Essential. |
| Block drivers, keyboard and pointer drivers, Virtio-GPU service | Program DMA-capable devices without an IOMMU, so they could reach any RAM. |
| Display service | Writes the scanout. Could show anything on screen. |
| Compositor | Sees window pixels and controls which view can receive focus. |
| Input service | Reads raw key events, controls the driver generation and translates text and shortcuts. |
| Renderer | On the floating desktop, reads the lent window images and writes the hidden output. The compositor controls the visible switch. |
| Hardware coordinator | Matches paired devices to drivers from a private snapshot. The kernel rechecks each device before a grant. |
| Desktop supervisor | Receives shortcut actions and directs the view. On the paired build it asks init to launch an installed window and passes on the user’s file selection. The compositor authorizes focus. |
| Terminal session | Sees all text and input of its terminal. |
| Filesystem providers | See and control all data on their volume. |

Trust depends on the resource. The [main shell](13-shell-and-commands.md#131-what-the-shell-holds) can direct changes in the collections it holds and request guest shutdown. A user must trust it with those actions. The kernel still isolates its private memory from other programs. A routine `echo` launch receives only output, while a file tool can also receive a grant to the chosen object.

## 15.3 What the kernel enforces

**Memory.**

- Each task has its own page tables. The program image, stack and message buffer are private. Device, exchange and [CPU object](04-memory.md#protected-cpu-objects) mappings require additional authority. Kernel mappings are supervisor-only. The null page is unmapped.
- W^X: pages are R, RW or RX, never writable and executable. NX is required at boot.
- The kernel's direct-map alias of a read-only user page is also read-only, and CR0.WP makes the kernel honour it.
- The stack has an unmapped guard page. The startup page is read-only.
- Frames are zeroed when allocated, so no task sees another's old data. Device DMA pages are quarantined instead of recycled.
- The TSS I/O bitmap denies user port access. Only a Port capability allows access, and only to the eight COM1 registers.

**Authority.**

- Handles are checked against the caller's own table, including the slot generation, on every use.
- CALL requires a live endpoint, a method equal in all 64 bits, a target other than the caller and a payload of at most 512 bytes. It can require a value or handle reply contract. All offers are validated before the call is queued and again on acceptance.
- Only the owning service can use MINT_ENDPOINT, revoke an entire method or publish readiness for it. A control holder can also issue endpoints to a live child. Any endpoint holder can [revoke its own descendants](06-capabilities-and-ipc.md#67-ancestry-and-revocation).
- Only a Factory holder (init) can create tasks. Only init can attach devices. Construction requires Control. A Control or Wait can observe a nonessential child's exit after startup. Collecting it requires a one-use Wait, which cannot move to that child. Inspection and termination require separate [task rights](../design/decisions.md#063--limit-process-control-to-authorized-commands).
- Startup names resolve only to the original grant in their slot, never to a later occupant.
- Revoked endpoints become tombstones that keep their slot, so revocation cannot be undone by reuse.

**Devices.** Only init holds the [trusted boot claim](10-devices-and-drivers.md#101-the-device-model). It must launch the right driver. On paired Q35, a slot in ATTACH denotes a role in the current boot inventory. Diagnostics can use fixed PCI addresses. The kernel checks the observed device lifetime, identifiers, class, register ranges and overlaps, restricts the mapped regions and owns interrupt configuration.

[Staged activation](10-devices-and-drivers.md#102-device-grants) checks the prepared mode before enabling bus mastering. Drivers already have writable device registers at that point and remain trusted. On exit the kernel disables bus mastering and decoding if the function still matches. It quarantines the DMA grant in either case.

**Disk writes.** [The trusted block issuer](10-devices-and-drivers.md#block-command-authority) constructs hardware commands privately and checks the authorized data range. A faulty provider cannot use its exchange page to change a sector address. The issuer, controller and boot configuration remain trusted. Protecting RAM through DMA isolation alone cannot restrict which sectors a controller writes. The diagnostic keeps the boot image separate and read-only.

**Resources.** The kernel limits the system to 32 task slots, 32 handles and 32 readiness methods per task, and eight offers per call. It [reserves capacity](09-init-and-supervision.md#914-recovery-capacity) for selected roles. Launch can fail when memory or a slot runs out. These limits alone cannot guarantee that a service will reply.

## 15.4 How authority flows

```mermaid
flowchart TD
    K["kernel bootstrap"] -->|"Factory, Port delegation, Frame stats, bundle"| INIT["init"]
    INIT -->|"COM1 port, COM1 interrupt"| CON["console"]
    INIT -->|"device grants"| DRV["drivers and display"]
    INIT -->|"binding, output, launcher,<br/>collections"| SH["shell"]
    TS -->|"controller, active input and line"| SH
    INIT -->|"raw events, reset"| INPUT["input service"]
    INIT -->|"keys, status, target"| TS["terminal session"]
    INIT -->|"focus"| SCENE["compositor"]
    INIT -->|"display, actions, session,<br/>snapshot, window launcher"| DESK["desktop supervisor"]
    SH -->|"output only"| ECHO["echo, installed command"]
    INIT -->|"one window connection"| APP["installed window application"]
    DESK -.->|"approves launch,<br/>one selected file"| APP
    SH -->|"one object (+ destination or entry)"| FILES["files"]
    SH -->|"object, keyboard, line"| EDIT["files edit"]
    SH -->|"chosen directories, foreground, launch"| WS["workspace shell"]
    DESK -->|"one surface, snapshot copy"| VIEW["terminal view"]
```

- A plain `rt.launch` supplies no external endpoints. The shell delegates a [temporary output grant](../design/decisions.md#062--scope-terminal-output-to-the-command) to each command. Storage commands add the object and interaction grants needed for their operation.
- Init reserves `os.` labels. A caller can supply output and a selected document through [dedicated tags](06-capabilities-and-ipc.md#611-startup-grants-and-names). The caller can choose the destination for output. A program must account for that when deciding what to print.
- A workspace shell sees only the directories it was given. Its `@source` is re-opened read-only.
- An [installed window application](08-native-runtime-and-apps.md#installed-window-applications) starts with one connection to the window service. It receives input only while focused, draws only its own content and can use a file only after the user selects it in a trusted panel. The user can revoke that file with **F3**. The package declares the most it may ask for, and approval at installation grants no file.
- The desktop supervisor withdraws a departed view's snapshot copies. The compositor [revokes its paint method](06-capabilities-and-ipc.md#612-example-replacing-a-terminal-view-safely) before issuing the replacement.
- A provider binds each session to one object and its rights on the server side, so knowing a sibling's name or ID grants nothing.

## 15.5 Known gaps

| Gap | Consequence | Plan |
|---|---|---|
| **No IOMMU enforcement** | DMA-capable drivers are fully trusted. Run the Q35 display and storage images only in a trusted VM. | [HW-05](../design/hardware-profiles.md#accepted-choices): enforced DMA domains and interrupt remapping for development and production |
| SMEP, SMAP, PCID, XSAVE not enabled | Less defence in depth against kernel bugs. Extended CPU state unsupported. | [HW-04, HW-02](../design/hardware-profiles.md#processor-and-platform-requirements) |
| No authenticated boot | Whoever can modify the boot volume controls the system. | Open |
| No users, login or permissions beyond capabilities | Everything runs on behalf of one local user. | Open |
| No resource quotas | Any launcher holder can consume task slots and frames. A program can run forever, although preemption keeps others running. Reservations protect only the selected roles. | [ADR 171](../design/decisions.md#171--account-for-work-in-hierarchical-resource-groups) and [ADR 175](../design/decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement), design only |
| Synchronous IPC without timeouts | A server that never replies stalls its clients, including init. | [ADR 037](../design/decisions.md#037--keep-init-minimal-and-responsive). [Waitable requests](06-capabilities-and-ipc.md#614-waitable-operations) cover the converted paths. |
| Limited foreground lifecycle | The [normal grid](12-terminal-and-input.md#changing-the-reader) suspends nested callers and revokes interactive grants at each handoff. The model allows one active command per terminal and no unrelated suspended jobs. | [ADR 033](../design/decisions.md#033--give-each-terminal-one-foreground-job-at-a-time) |
| Scope of forced stops | Desktop shells can stop a command in either terminal. Helpers may survive and accepted writes may complete. | [ADR 063](../design/decisions.md#063--limit-process-control-to-authorized-commands) |
| Whole-record message copies | The kernel copies all 528 bytes. A service that does not clear its reply could return another client's bytes. Current services clear or rebuild replies. | Service discipline |
| Control handles are powerful | A holder can derive an endpoint for any method of the child. Only init holds them for system services. | By design: never transfer control |
| Essential services halt the system | An init or console fault stops the machine. On the paired guest the [host launcher warns the user](03-boot.md#310-interrupt-controllers-and-timers) and a save in progress can be uncertain. | By design for now |

## 15.6 Isolation tests

| Test | What it proves |
|---|---|
| `probe` in the isolation scenario | An output-only command has no input, launcher, serial, line editor, keyboard or display grant, cannot READ, LINE_EDIT, TERMINAL_CLEAR, KEY_EVENT or PRESENT through its WRITE endpoint, cannot ATTACH, CREATE, MAKE_WAIT, read frame statistics or use the port, and cannot send oversized messages. |
| `fault kernel`, `startup`, `guard`, `instruction`, `device`, `display` | Writes to kernel memory, the read-only startup page, the stack guard, the device window and the display window fault in ring 3, as does a trap instruction. The shell reports `Command faulted. Check for changes.` and keeps working. |
| Two 255-byte selectors with a shared 254-byte prefix | Exact selector matching. Each child sees only its own grants. |
| Scheduler scenario object tests | Per-session objects stay isolated across delegation, read-only grants, revocation, reuse and faults. |
| `fsprobe` (storage tests) | A delegated read-only document cannot reach a sibling, write, or attach a device. Sessions are reclaimed and reopened. |
| `make test-grid` recovery image | On the graphical boot an output-only command cannot read keys, edit the line or attach the keyboard. Private window roles cannot be launched from the shell. |
| [Delayed writer](../../tools/test_grid.py#L1289) | A workspace helper loses its terminal writer and a duplicate after return. An independent grant remains usable. |
| [Installed window grants](../../tools/test_window_document.py) (`make -j1 test-installed-window`) | An installed application starts without collection, keyboard, display, power or desktop grants. A selected file exposes no sibling. A read-only choice refuses a save, and revocation ends access. |
| Compositor experiment | A client cannot read a sibling surface's keys, inject keys, or use stale focus revisions or old endpoints after compositor replacement. |
| `fatal-init`, `fatal-console` | An essential fault halts with a diagnostic. |
| `make test-kernel-stop` | A fatal kernel stop on the paired guest [reaches the host launcher](../../tools/test_kernel_stop.py), which warns the user and leaves the disk for a cold check. |
