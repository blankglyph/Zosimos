package abi

PAGE :: 4096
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
#assert(size_of(Boot) <= PAGE)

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

SELF :: 1
FACTORY :: 2
PORT :: 3
FRAME_STATS :: 4

// Syscall numbers and results use the same signed machine word on both sides.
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

// ELF PT_LOAD permissions, reused by SYS_MAP.
X :: 1
W :: 2
R :: 4

// WAIT_ANY accepts full handles and reports slot sets in Wait_Result.
HANDLE_COUNT :: 32
SYS_WAIT_ANY :: 17
SYS_SET_READY :: 18
WOULD_BLOCK :: -9
FOREVER :: -1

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

SYS_REVOKE_DESCENDANTS :: 26
SYS_ENDPOINT_INFO :: 27

// CALL and WAIT_ANY read full task-local handles from a separate area.
// Slot zero is unused. The quotient is a non-wrapping slot generation.
Handle_List :: [HANDLE_COUNT]u64
HANDLES_OFFSET :: COMPLETION_OFFSET - size_of(Handle_List)
#assert(HANDLES_OFFSET % align_of(Handle_List) == 0)
#assert(size_of(Message) <= HANDLES_OFFSET && size_of(Startup) <= HANDLES_OFFSET)
#assert(MAX_OFFERS <= HANDLE_COUNT && HANDLE_COUNT <= 63)

// Status is returned in RAX. Copy this record before staging another page.
Wait_Result :: struct {
	ready, closed, flags: u64,
}
WAIT_RESULT_OFFSET :: HANDLES_OFFSET - size_of(Wait_Result)
WAIT_EXPIRED :: u64(1)
WAIT_RELATIVE :: 0 // milliseconds, zero polls and FOREVER blocks
WAIT_ABSOLUTE :: 1 // monotonic nanoseconds
#assert(size_of(Wait_Result) == 24 && WAIT_RESULT_OFFSET % align_of(Wait_Result) == 0)
#assert(size_of(Message) <= WAIT_RESULT_OFFSET && size_of(Startup) <= WAIT_RESULT_OFFSET)

Request_Kind :: enum u64 { None, Replied, Rejected, Unknown }
Request_Result :: struct {
	kind: Request_Kind,
	value: int,
}
REQUEST_RESULT_OFFSET :: WAIT_RESULT_OFFSET - size_of(Request_Result)
#assert(REQUEST_RESULT_OFFSET % align_of(Request_Result) == 0)
#assert(size_of(Message) <= REQUEST_RESULT_OFFSET && size_of(Startup) <= REQUEST_RESULT_OFFSET)

slot_of :: proc "contextless" (handle: u64) -> u64 {
	return handle % HANDLE_COUNT
}

// ATTACH(child, slot, source, lifetime) requires the private PCI boot view.
// Only storage devices support exchange pages for filesystem clients. With a
// source, slot also holds which of the driver's pages the client receives.
SYS_ATTACH :: 28
EXCHANGE_PAGES :: 3
EXCHANGE_SHIFT :: 8
DEVICE_BASE :: 0x4800_0000
DEVICE_DMA :: DEVICE_BASE+0x10000
DEVICE_INFO :: DEVICE_BASE+0x20000
EXCHANGE :: DEVICE_BASE+0x21000
Device_Info :: struct {
	config: [64]u32,
	dma: [8]u64,
	bar, bytes: u64,
}
SYS_CONTROL_ENDPOINT :: 29
SYS_REARM_SERIAL :: 30
// Private paired Q35 grants on the factory. No arbitrary port access.
HOST_READER :: 0x484901
HOST_RETRY :: 0x484902
HOST_ROUTE :: 0x484903
HOST_VERSION :: 1

// Private paired COM2 capture requests. An unchanged reply refuses.
// Permission is explicit and never aliases the firmware marker (0xf4).
HOST_ARM :: 0xe0
HOST_CHECK :: 0xe8
HOST_CHECK_NEXT :: 0xec
HOST_ALLOW :: 0x10

capture_notice :: proc "contextless" (value: int) -> bool {
	return value == HOST_ARM || value == HOST_CHECK || value == HOST_CHECK_NEXT
}
SYS_DEVICE_IRQ :: 31
SYS_MONOTONIC_NS :: 32
// Factory-private keys name reservations, never tasks or client authority.
SYS_CREATE_RESERVED :: 33
SYS_RETIRE_RESERVATION :: 34

// The creator can reserve non-retaining, exact-task authority before START.
// These rights neither grant WAIT nor survive the target's lifetime.
SYS_TASK_ACCESS :: 35
SYS_INSPECT :: 36
SYS_TERMINATE :: 37
SYS_SUBMIT :: 38
SYS_COLLECT :: 39
SYS_ACCEPT_LOCAL :: 40
// Private init to kernel platform operation. No application grant.
SYS_POWER :: 41
POWER_OFF :: 1
POWER_RESET :: 2
INSPECT :: 1
TERMINATE :: 2
// Private TASK_ACCESS operation for init's two reserved shell roles.
// Attach only the stop bit at construction, returning no second handle.
RETAIN_SHELL_STOP :: 0x534801
FIRST_SHELL :: 1
SHELL_COUNT :: 2
RUNNABLE :: 1
BLOCKED :: 2
SPACE_TABLES :: 4
LAUNCH_FRAMES :: SPACE_TABLES + STACK_PAGES + 2 // buffer and startup

// Separate from the ELF window. START takes a page count, never a base,
// physical page or permission bits. Include the leaf tables in reservations.
PRIVATE_BASE :: 0x4040_0000
PRIVATE_MAX_PAGES :: 1024
LEAF_PAGES :: 512
#assert(PRIVATE_BASE % (PAGE*LEAF_PAGES) == 0 && USER_END < PRIVATE_BASE)
#assert(PRIVATE_BASE+PRIVATE_MAX_PAGES*PAGE <= DEVICE_BASE)

private_tables :: proc "contextless" (pages: int) -> int {
	return (pages+LEAF_PAGES-1)/LEAF_PAGES
}

// Dedicated Q35 diagnostic function, separate from storage and GPU grants.
KEYBOARD_SLOT :: 9
POINTER_SLOT :: 11 // 10 is the optional display timing device.
VIRTIO_INPUT :: 0x10521af4
