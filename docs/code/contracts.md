# Shared addresses, layouts and operation numbers

`shared/abi/abi.odin` defines the numbers and byte layouts that let separately compiled parts of Zosimos communicate. A handle slot, a message operation and a syscall number can have the same numeric value. The argument position determines which one the kernel expects.

## [shared/abi/abi.odin](../../shared/abi/abi.odin)

See the [ABI 22 syscall table](abi.md#calls-into-the-kernel) and [storage contracts](storage.md) for the device mappings and protocols. The loader supplies validated ACPI information when available. The Q35 timer needs the local APIC address, ECAM indication and PM timer port. CPU discovery does not start additional processors.

### Memory layout

The following constants combine the [shared ABI](../../shared/abi/abi.odin) and [boot placement](../../shared/abi/placement.odin) declarations.

```odin
PAGE :: 4096
BOOT_LIMIT :: 256<<20
DIRECT_BASE :: u64(0xffff_8000_0000_0000)
KERNEL_BASE :: 0x0400_0000
USER_BASE :: 0x4000_0000
USER_END :: USER_BASE + 2 * 1024 * 1024
STARTUP :: USER_END - PAGE
BUFFER :: STARTUP - PAGE
STACK_TOP :: BUFFER
STACK_PAGES :: 16
IMAGE_LIMIT :: STACK_TOP - (STACK_PAGES + 1) * PAGE
BUNDLE :: 0x5000_0000
MAX_BUNDLE :: 4 * 1024 * 1024
VERSION :: 22
MAGIC :: 0x4f44494e4f533031
```

| Symbol | Meaning |
| --- | --- |
| [`PAGE`](../../shared/abi/abi.odin#L3) | One 4,096-byte page. The low 12 address bits select a byte within it. Page mapping, file copies and stack sizing use this unit. |
| [`BOOT_LIMIT`](../../shared/abi/placement.odin) | Exclusive upper bound for staging and early tables. [`LOW_DMA_END`](../../shared/abi/dma.odin) separately bounds the trusted device paths. |
| `DIRECT_BASE` | Offset of the kernel’s sparse supervisor RAM slot. |
| [`KERNEL_BASE`](../../shared/abi/abi.odin) | Linked virtual address `0x04000000` (64 MiB). The loader places segments in independently allocated runs. |
| [`USER_BASE`](../../shared/abi/abi.odin#L5) | Beginning of each private image at `0x40000000` (1 GiB). Subtract this before calculating a private leaf-table index. |
| [`USER_END`](../../shared/abi/abi.odin#L6) | Exclusive end `0x40200000` of the 2 MiB private window. One 512-entry leaf table covers this entire range. |
| [`STARTUP`](../../shared/abi/abi.odin#L7) | Read-only final page at `0x401ff000`. Contains `Startup`, which remains available after the message buffer is overwritten. |
| [`BUFFER`](../../shared/abi/abi.odin#L8) | [Private buffer](../guides/boot-and-memory.md#how-the-private-buffer-is-shared-between-operations) at `0x401fe000` with separate message, handle list and completion regions. The launcher also stages one executable page or startup record here before a syscall. |
| [`STACK_TOP`](../../shared/abi/abi.odin#L9) | Exclusive top of the downward-growing user stack. It coincides with the beginning of `BUFFER`. Initial RSP is eight bytes lower. |
| [`STACK_PAGES`](../../shared/abi/abi.odin#L10) | Sixteen 4 KiB pages give each task 64 KiB of writable, non-executable stack. |
| [`IMAGE_LIMIT`](../../shared/abi/abi.odin#L11) | Exclusive end of image space at `0x401ed000`. The extra page in `STACK_PAGES + 1` leaves an unmapped guard below the stack. |
| [`BUNDLE`](../../shared/abi/abi.odin#L12) | Address `0x50000000` where only `init` sees the boot archive. The loader's physical archive address is stored separately in `Boot.bundle`. |
| [`MAX_BUNDLE`](../../shared/abi/abi.odin#L13) | Maximum tar length of 4 MiB. Two 512-entry page tables can map this many bytes at 4 KiB per entry. |
| [`VERSION`](../../shared/abi/abi.odin#L14) | Shared ABI version 22. The kernel checks boot and startup records, and `init` queries the running kernel with `SYS_VERSION`. |
| [`MAGIC`](../../shared/abi/abi.odin#L15) | Identifies the boot record with the numeric tag `0x4f44494e4f533031`. `kernel_main` checks this along with the version before using the handoff. |

### Records in memory

```odin
// ELF parsing stays outside the kernel. The kernel consumes bounded page recipes.
Segment :: struct {
	address, source, file_size, memory_size, flags: u64,
}
Image :: struct {
	entry, count: u64,
	segments: [8]Segment,
}
Boot :: struct {
	magic, version: u64,
	memory_map, map_size, stride: u64,
	bundle, bundle_size: u64,
	kernel, init: Image,
	local_apic, ecam: u64,
	pm_timer, cpus: u32,
	display: Framebuffer,
	origin: Boot_Origin,
	info, raw, raw_size, tables, map_version, run_count: u64,
	runs: [BOOT_RUNS]Boot_Run,
	table_pages: u64,
}
```

```odin
Task_Label :: [32]u8
Payload :: [512]u8

Grant_Name :: struct {
	length: u8,
	bytes: [31]u8,
}

Startup :: struct {
	version, bundle_size, label_len, data_len: u64,
	label: Task_Label,
	data: Payload, // Opaque to the kernel.
	grants: [HANDLE_COUNT]Grant_Name, // Indexed by startup slot. Labels belong to user space.
	display: Display_Layout, // Kernel supplied. Zero unless the child owns the display mapping.
	private_pages: u64, // Kernel supplied. Zero unless START granted private RAM.
}
Message :: struct {
	op, length: u64,
	bytes: Payload,
}
#assert(size_of(Startup) <= PAGE && size_of(Message) <= PAGE)
```

| Symbol | Meaning |
| --- | --- |
| [`Segment`](../../shared/abi/abi.odin#L18) | Describes one nonempty ELF load region. Copy the initialized prefix to its destination and zero the remaining memory. Permissions apply to whole pages. |
| [`Segment.address`](../../shared/abi/abi.odin#L19) | First destination virtual address. The ELF reader requires page alignment and a start inside the permitted range. |
| [`Segment.source`](../../shared/abi/abi.odin#L19) | Address of the initialized bytes in the reader's current mapping, computed as the file base plus the program header's file offset. |
| [`Segment.file_size`](../../shared/abi/abi.odin#L19) | Number of bytes to copy from the source. Past this point, the remaining segment memory starts at zero. |
| [`Segment.memory_size`](../../shared/abi/abi.odin#L19) | Total bytes to make available, including any uninitialized tail. This determines the extent checked for overlap. |
| [`Segment.flags`](../../shared/abi/abi.odin#L19) | Permissions from the ELF program header. Only readable, readable and writable, or readable and executable combinations are accepted. |
| [`Image`](../../shared/abi/abi.odin#L21) | Validated load plan for a single executable. `parse` fills it without allocating or mapping pages. Consumers walk only the first `count` segments. |
| [`Image.entry`](../../shared/abi/abi.odin#L22) | Initial instruction address. The parser requires this byte to come from the file-backed part of an executable segment. |
| [`Image.count`](../../shared/abi/abi.odin#L22) | Number of populated entries in `segments`. Empty and irrelevant program headers do not contribute. |
| [`Image.segments`](../../shared/abi/abi.odin#L23) | Fixed storage for up to eight load regions. A ninth nonempty load region makes `parse` fail. |
| [`Boot`](../../shared/abi/abi.odin#L25) | Loader-to-kernel handoff passed in RDI. It identifies the memory map and archive and describes the kernel already copied into RAM and the first task still to be mapped. |
| [`Boot.magic`](../../shared/abi/abi.odin#L26) | Record identifier initialized by `efi_main` and compared to `abi.MAGIC` before memory initialization. |
| [`Boot.version`](../../shared/abi/abi.odin#L26) | Layout version expected to equal [`abi.BOOT_VERSION`](../../shared/abi/origin.odin). A mismatch stops the kernel before it interprets the map. |
| [`Boot.memory_map`](../../shared/abi/abi.odin#L27) | Physical base of the firmware descriptor buffer. The loader reserves it below `BOOT_LIMIT`. |
| `Boot.info`, `raw`, `raw_size`, `tables`, `map_version`, `run_count`, `runs`, [`table_pages`](../../shared/abi/abi.odin#L36) | [Private version 3 layout](../manual/03-boot.md#35-the-boot-handoff) with physical staging, exact kernel backing and the size of the transition table allocation in pages. |
| [`Boot.map_size`](../../shared/abi/abi.odin#L27) | Actual byte count of the final map. The loader resets this field to the buffer capacity before each attempt. |
| [`Boot.stride`](../../shared/abi/abi.odin#L27) | Distance in bytes from one descriptor to the next. Firmware may return more bytes per entry than the fields the kernel reads. |
| [`Boot.bundle`](../../shared/abi/abi.odin#L28) | Physical start of the verified archive in loader-owned memory. The kernel maps these frames into `init` at `BUNDLE`. |
| [`Boot.bundle_size`](../../shared/abi/abi.odin#L28) | Exact number of bytes in the archive. Bounds the map loop and the file searches performed by `init`. |
| [`Boot.kernel`](../../shared/abi/abi.odin#L29) | Describes the loaded kernel. Its entry drives the handoff and its segments tell the kernel which linked pages may execute or be written. |
| [`Boot.init`](../../shared/abi/abi.odin#L29) | Load plan for the launcher. Sources still point into the archive when `bootstrap` copies the first task's private pages. |
| [`Boot.display`](../../shared/abi/framebuffer.odin) | Optional 32-byte descriptor. Physical base and byte capacity are 64-bit. Width, height, pitch in pixels and RGBX/BGRX tag are 32-bit. All zero means no usable linear mode. |
| [`Boot.origin`](../../shared/abi/origin.odin) | Bounded [volume observations](../manual/03-boot.md#boot-origin-evidence) for early resolution. They confer no device rights. |
| [`Startup`](../../shared/abi/abi.odin#L47) | Read-only record delivered to a new task. Four 64-bit words precede the diagnostic label and opaque startup data, followed by the grant name table, display layout and private page count. The launcher constructs it on its own staging page before START takes a copy. |
| [`Startup.version`](../../shared/abi/abi.odin#L48) | Must equal the running ABI version. `prepare` checks this before creating the task's stack. |
| [`Startup.bundle_size`](../../shared/abi/abi.odin#L48) | Archive length supplied to `init`. Ordinary launches leave this field zero and receive no archive mapping. |
| [`Startup.label_len`](../../shared/abi/abi.odin#L48) | Bytes in the diagnostic label, at most 32. |
| [`Startup.data_len`](../../shared/abi/abi.odin#L48) | Bytes of startup data, at most 512. |
| [`Startup.label`](../../shared/abi/abi.odin#L49) | Display text for diagnostics. Labels can repeat. |
| [`Startup.data`](../../shared/abi/abi.odin#L50) | The launcher stores the counted selector and argument vector here for applications. The kernel gives init a [version 8 PCI view](../../shared/abi/pci.odin) with primary and standby role observations, the data candidate count, keyboard modes and private boot evidence. Only the pointer observation goes to the diagnostic matcher. |
| [`Startup.grants`](../../shared/abi/abi.odin#L51) | Labels indexed by original slot. `rt.handle` checks that the original grant still occupies the slot. |
| [`Startup.display`](../../shared/abi/framebuffer.odin) | The kernel supplies four 32-bit fields for an attached display. Width, height, stride and format are zero for all other children. |
| [`Startup.private_pages`](../../shared/abi/abi.odin#L53) | Kernel-approved count at offset 1616. A positive count maps private RAM at `0x40400000`. |
| [`Message`](../../shared/abi/abi.odin#L55) | Request or reply occupying the first 528 bytes of the message page. Delivery copies the whole structure. The syscall result travels separately in RAX. |
| [`Message.op`](../../shared/abi/abi.odin#L56) | Opaque method number. The kernel compares all 64 bits with the endpoint grant. |
| [`Message.length`](../../shared/abi/abi.odin#L56) | Number of meaningful payload bytes. The kernel checks this against the array capacity before delivering requests or replies. |
| [`Message.bytes`](../../shared/abi/abi.odin#L57) | Inline 512-byte payload, such as a launch request or one received character. Consumers use only the declared prefix. |

### Initial handles

```odin
SELF :: 1
FACTORY :: 2
PORT :: 3
FRAME_STATS :: 4
```

| Symbol | Meaning |
| --- | --- |
| [`SELF`](../../shared/abi/abi.odin#L61) | Slot 1 holds a receive capability targeting the current task. `init` also uses its own receive handle to derive the shell's launch endpoint. |
| [`FACTORY`](../../shared/abi/abi.odin#L62) | Slot 2 in `init` allows CREATE. Slot 2 serves a different purpose in the shell because each task has its own table. |
| [`PORT`](../../shared/abi/abi.odin#L63) | Slot 3 in `init` grants port delegation authority. GRANT with operation zero installs COM1 access in the console, which resolves its own `os.serial` grant. |
| [`FRAME_STATS`](../../shared/abi/abi.odin#L64) | Init holds the capability to query free frames in slot 4. |

The [user-space protocol package](../../shared/protocol/protocol.odin) defines grant labels and methods.

| Symbol | Meaning |
| --- | --- |
| [`INPUT`](../../shared/protocol/protocol.odin#L4) | `os.input` in the shell calls the console with READ. Ordinary commands receive no input by default. |
| [`OUTPUT`](../../shared/protocol/protocol.odin#L5) | `os.output` names the shell’s console WRITE endpoint or an app’s optional delegated WRITE endpoint. It gives no access to serial registers. |
| [`LAUNCHER`](../../shared/protocol/protocol.odin#L6) | `os.launcher` in the shell calls `init` with LAUNCH. |
| [`SERIAL`](../../shared/protocol/protocol.odin#L7) | `os.serial` grants COM1 access to the console. |
| [`CONSOLE_SETUP`](../../shared/protocol/protocol.odin#L8) | The console uses `os.console_setup` once to announce readiness to init. |
| [`STATS`](../../shared/protocol/protocol.odin#L9) | `os.frame_stats` lets the scheduler test client query frame accounting. |

### Service operations

```odin
READ :: 1
WRITE :: 2
LAUNCH :: 3
CONSOLE_READY :: 4
```

| Symbol | Meaning |
| --- | --- |
| [`READ`](../../shared/protocol/protocol.odin#L11) | Operation 1 requests up to 256 bytes. A one-byte argument gives capacity minus one. |
| [`WRITE`](../../shared/protocol/protocol.odin#L12) | Operation 2 sends up to 256 bytes. Success returns the accepted prefix length and zero payload bytes. |
| [`LAUNCH`](../../shared/protocol/protocol.odin#L13) | Operation 3 sends optional output and private grant tags, a counted name and an argument vector to `init`. Init grants this endpoint with a capability reply. |
| [`CONSOLE_READY`](../../shared/protocol/protocol.odin#L14) | Operation 4 announces console readiness without offers. |

### System calls

```odin
SYS_VERSION :: 0
SYS_EXIT :: 1
SYS_CALL :: 2
SYS_RECEIVE :: 3
RECEIVE_POLL :: 1
SYS_REPLY :: 4
SYS_CREATE :: 5
SYS_MAP :: 6
SYS_GRANT :: 7
SYS_START :: 8
SYS_ABORT :: 9
SYS_WAIT :: 10
SYS_IN :: 11
SYS_OUT :: 12
SYS_SLEEP_TICK :: 13
SYS_STATS :: 14
SYS_GRANT_WITH_REPLY_CAP :: 15
SYS_MAKE_WAIT :: 16
```

| Symbol | Meaning |
| --- | --- |
| [`SYS_VERSION`](../../shared/abi/abi.odin#L67) | Call 0 returns the running ABI version for `init` to compare with its compiled value. |
| [`SYS_EXIT`](../../shared/abi/abi.odin#L68) | Call 1 finishes the current task with the signed status in the first argument. It never resumes the caller. |
| [`SYS_CALL`](../../shared/abi/abi.odin#L69) | Call 2 sends the message page through a matching endpoint and waits for a reply. |
| [`SYS_RECEIVE`](../../shared/abi/abi.odin#L70) | Call 3 accepts a caller and returns the offer count. Mode 0 waits. Mode 1 (`RECEIVE_POLL`) returns WOULD_BLOCK when no caller is queued. A prior unanswered call gives `BUSY`. |
| [`SYS_REPLY`](../../shared/abi/abi.odin#L72) | Call 4 returns a result to the outstanding caller. For a capability reply, move an endpoint or wait handle into the reserved slot. |
| [`SYS_CREATE`](../../shared/abi/abi.odin#L73) | Call 5 uses the reusable factory handle to reserve a building task. Returns a new control handle. |
| [`SYS_MAP`](../../shared/abi/abi.odin#L74) | Call 6 copies the full staging page into unused image space of a building child with the requested permissions. |
| [`SYS_GRANT`](../../shared/abi/abi.odin#L75) | Call 7 takes a child handle, destination slot, source handle and operation. It installs an ordinary endpoint, COM1 access, a serial interrupt, frame statistics or a private [host notice grant](../../kernel/host_notice.odin). |
| [`SYS_START`](../../shared/abi/abi.odin#L76) | Call 8 reads the staged startup record, checks the entry page and prepares the child to run. A nonzero third argument marks it essential. The fourth requests [private pages](abi.md#program-entry), zero by default. |
| [`SYS_ABORT`](../../shared/abi/abi.odin#L77) | Call 9 discards an unfinished child, frees its mappings and clears the parent's control slot. |
| [`SYS_WAIT`](../../shared/abi/abi.odin#L78) | Call 10 consumes a wait handle and writes a completion record, blocking if necessary. The syscall status is separate from the child’s result. |
| [`SYS_IN`](../../shared/abi/abi.odin#L79) | Call 11 reads a byte at COM1 base plus the supplied offset. A port capability requires an offset below eight. A paired [Host_Notice](syscalls.md#syscall) owner can read one pending notice at offset zero. |
| [`SYS_OUT`](../../shared/abi/abi.odin#L80) | Call 12 writes the low byte of the third argument to a permitted COM1 register. A Host_Notice owner can instead answer the pending notice at offset zero. |
| [`SYS_SLEEP_TICK`](../../shared/abi/abi.odin#L81) | Call 13 suspends the caller until the next timer tick. The wake-up result is zero. |
| [`SYS_STATS`](../../shared/abi/abi.odin#L82) | Call 14 returns the task's own preemption counter for selector zero or the number of free frames with a Frame_Stats capability. |
| [`SYS_GRANT_WITH_REPLY_CAP`](../../shared/abi/abi.odin#L83) | Call 15 installs an endpoint requiring one capability on success. |
| [`SYS_MAKE_WAIT`](../../shared/abi/abi.odin#L84) | Call 16 converts a started nonessential task’s control into a new wait handle in the same slot. The old handle becomes stale. |

### Wait sets and readiness

```odin
// WAIT_ANY accepts full handles and reports slot sets in Wait_Result.
HANDLE_COUNT :: 32
SYS_WAIT_ANY :: 17
SYS_SET_READY :: 18
WOULD_BLOCK :: -9
FOREVER :: -1
```

CALL offers and WAIT_ANY inputs use [`Handle_List`](../../shared/abi/abi.odin#L144) at [`HANDLES_OFFSET`](../../shared/abi/abi.odin#L145) in the task's private buffer. WAIT_ANY takes the total count, time, number of trailing release watches and mode. [`slot_of`](../../shared/abi/abi.odin#L170) extracts the slot for testing a result bit. Only the kernel can validate a generation.

The [event contract](abi.md#waitable-events) uses one bit per slot. SYS_WAIT_ANY returns status separately from the ready mask, closed mask and expiry flag at offset 3768. [SYS_MONOTONIC_NS](../../shared/abi/abi.odin#L208) reads the shared deadline clock. SYS_SET_READY publishes an operation’s level for the caller’s own service. FOREVER is a timeout argument. WOULD_BLOCK is a service result.

### Capability operations

[`SYS_REVOKE_DESCENDANTS`](../../shared/abi/abi.odin#L139) is call 26. It invalidates the [copies beneath a retained endpoint](abi.md#capability-lifetime-and-revocation).

The [transfer rules](abi.md#capability-transfer-and-cleanup) describe ownership on success, failure and owner death.

```odin
SYS_CLOSE :: 19
SYS_DUPLICATE :: 20
SYS_MINT_ENDPOINT :: 21
SYS_ACCEPT_ENDPOINT :: 22
SYS_GRANT_COPY :: 23
SYS_REVOKE :: 24

SYS_STARTUP_HANDLE :: 25
MAX_OFFERS :: 8
REPLY_VALUE :: 1
REPLY_HANDLE :: 2
```

### Waitable requests

[ACCEPT_LOCAL](abi.md#calls-into-the-kernel) uses call 40 to consume one offer addressed to the receiving task. It returns the method in `message.op` without transferring a handle.

[SUBMIT and COLLECT](abi.md#waitable-requests) use calls 38 and 39. A successful collection writes a 16-byte `Request_Result` at `BUFFER + 3752`. This record is separate from WAIT_ANY and child completion. Only a reply restores the message. An accepted request that lost its reply can still have effects.

### Process completion

[WAIT](abi.md#structured-process-completion) uses the tail of the private buffer page. `.Exited` carries the exact exit code and `.Faulted` carries exception details. [`.Terminated`](abi.md#managed-commands) records a forced stop. A failed wait clears the record to `.None`.

```odin
// WAIT reports syscall success separately from the child's result. The last
// bytes of the private buffer page are outside the IPC and startup records.
Completion_Kind :: enum u64 { None, Exited, Faulted, Terminated }
Fault_Info :: struct {
	vector, error_code, instruction_pointer: u64,
	address: u64, // Only valid for PAGE_FAULT.
}
PAGE_FAULT :: 14
Completion :: struct {
	kind: Completion_Kind,
	exit_code: int,
	fault: Fault_Info,
}
COMPLETION_OFFSET :: PAGE - size_of(Completion)
#assert(size_of(Completion) == 48 && COMPLETION_OFFSET % align_of(Completion) == 0)
#assert(size_of(Message) <= COMPLETION_OFFSET && size_of(Startup) <= COMPLETION_OFFSET)
```

### Negative results

```odin
INVALID :: -1
DENIED :: -2
BUSY :: -3
NO_SPACE :: -4
NOT_FOUND :: -5
// -6 was the fault sentinel in ABI 6.
BAD_IMAGE :: -7
CLOSED :: -8
DEADLOCK :: -10 // Refused a circular call or indefinite single dependency.
ABANDONED :: -11 // REPLY consumed the pending obligation, no transfer took place.
CANCELLED :: -12 // A guarded request was stopped. Check its disposition.
```

| Symbol | Meaning |
| --- | --- |
| [`INVALID`](../../shared/abi/abi.odin#L86) | Result −1 indicates malformed input or an invalid operation, such as an oversize message, unknown syscall or reply without a caller. |
| [`DENIED`](../../shared/abi/abi.odin#L87) | Result −2 indicates missing authority or an operation the capability does not permit. Waiting twice also reaches this result. |
| [`BUSY`](../../shared/abi/abi.odin#L88) | Result −3 signals a conflict with work in progress. For example, a server must resolve its previous reply before receiving again. |
| [`NO_SPACE`](../../shared/abi/abi.odin#L89) | Result −4 reports exhausted capacity, such as no available task, handle slot or physical frame. |
| [`NOT_FOUND`](../../shared/abi/abi.odin#L90) | Result −5 covers missing program names and requests to launch a reserved service as an application. The shell prints `Unknown command. Type help for a list.` |
| [`BAD_IMAGE`](../../shared/abi/abi.odin#L92) | Result −7 indicates a rejected executable or a proposed start page that is absent or non-executable. |
| [`CLOSED`](../../shared/abi/abi.odin#L93) | Result −8 wakes a blocked client whose peer terminated before replying. |
| [`WOULD_BLOCK`](../../shared/abi/abi.odin#L107) | Result −9 indicates that an operation is not ready. |
| [`DEADLOCK`](../../shared/abi/abi.odin#L94) | Result −10 refuses a [circular call or child wait](abi.md#circular-waits) before it blocks. |
| [`ABANDONED`](../../shared/abi/abi.odin#L95) | Result −11 consumes an orphaned reply obligation. No handle moved. |
| [`CANCELLED`](../../shared/abi/abi.odin#L96) | Result −12 reports cancellation of a request or its guard. Check the request disposition. |

### ELF permission bits

```odin
X :: 1
W :: 2
R :: 4
```

| Symbol | Meaning |
| --- | --- |
| [`X`](../../shared/abi/abi.odin#L99) | Bit 0 allows instruction execution. `page_flags` sets the hardware no-execute bit when this flag is absent. |
| [`W`](../../shared/abi/abi.odin#L100) | Bit 1 allows writes. Both the ELF reader and mapper reject any combination that also requests execution. |
| [`R`](../../shared/abi/abi.odin#L101) | Bit 2 denotes read permission. Every accepted segment includes it. The numeric value 4 here belongs to ELF flags, distinct from x86 page-table bits. |

[Back to the function index](README.md)
