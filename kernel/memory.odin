package kernel

import "os:abi"

foreign {
	load_tables :: proc "c" (root: u64) ---
	flush_context :: proc "c" () ---
	flush_page :: proc "c" (address: u64) ---
}

PRESENT :: 1
WRITABLE :: 2
USER :: 4
NX :: u64(1)<<63
ADDRESS :: u64(0x000f_ffff_ffff_f000)
BRANCH :: PRESENT | WRITABLE | USER

Page :: [abi.PAGE]u8
Table :: [512]u64
PRIVATE_PD :: (abi.PRIVATE_BASE-abi.USER_BASE) >> 21
PRIVATE_TABLES :: abi.PRIVATE_MAX_PAGES / len(Table)
#assert(len(Table) == abi.LEAF_PAGES && PRIVATE_TABLES*len(Table) == abi.PRIVATE_MAX_PAGES)
Space :: struct {
	root, directory, user_pd, leaves: u64,
	reservation: ^Reservation,
}
// UEFI defines Type as 32 bits. Padding before physical may hold anything.
Descriptor :: struct {
	kind: u32,
	physical, virtual, pages, attributes: u64,
}

free_list: [abi.RAM_LIMIT / abi.PAGE]u32
free_count: int
kernel_root, kernel_pd: u64
bundle_tables: [2]u64

table :: proc "contextless" (frame: u64) -> ^Table {
	return cast(^Table)uintptr(frame)
}

// A detached object leaf represents its dense prefix of data frames
// plus the table itself. Only the stack top of that group is valid.
// Its low bits count remaining data pages. No task can map the table,
// and each data alias stays read-only until that frame is popped.
#assert(len(Table) < abi.PAGE && abi.RAM_LIMIT <= 1<<32)
release_leaf :: proc "contextless" (pt: u64, count: int) {
	free_count += count
	release(pt|u64(count))
}

alloc :: proc "contextless" () -> u64 {
	if free_count <= held_frames { return 0 }
	free_count -= 1
	frame := u64(free_list[free_count])
	when abi.BULK || abi.OBJECT_TEST {
		if count := frame&(abi.PAGE-1); count != 0 {
			// Leave the plain table frame on top after the last page.
			free_list[free_count-1] = u32(frame-1)
			frame = table(frame&ADDRESS)[count-1]&ADDRESS
			protect_alias(frame, true)
		}
	}
	(cast(^Page)uintptr(frame))^ = {}
	return frame
}

release :: proc "contextless" (frame: u64) {
	free_list[free_count] = u32(frame)
	free_count += 1
}

boot_frame :: proc "contextless" () -> u64 {
	frame := alloc()
	if frame == 0 { panic_kernel("insufficient boot memory") }
	return frame
}

direct_entry :: proc "contextless" (frame: u64) -> ^u64 {
	pt := table(table(kernel_pd)[frame >> 21] & ADDRESS)
	return &pt[(frame >> 12)&511]
}

protect_alias :: proc "contextless" (frame: u64, writable: bool) {
	entry := direct_entry(frame)
	if writable { entry^ |= WRITABLE } else { entry^ &~= WRITABLE }
	when ODIN_OS == .Freestanding { flush_page(frame) }
}

// For a validated handoff, exclude even partial pages of RAM-backed scanout.
display_page :: proc "contextless" (fb: abi.Framebuffer, address: u64) -> bool {
	return address < fb.base+fb.bytes && address+abi.PAGE > fb.base
}

memory_init :: proc "contextless" (boot: ^abi.Boot) {
	if boot.stride < size_of(Descriptor) || boot.map_size % boot.stride != 0 ||
	   boot.map_size > 128<<10 || boot.bundle_size > abi.MAX_BUNDLE {
		panic_kernel("invalid memory map or bundle size")
	}
	// Only EfiConventionalMemory is free. Loader data (including the kernel,
	// map, handoff and boot archive) stays reserved for this entire boot.
	for offset: u64 = 0; offset < boot.map_size; offset += boot.stride {
		d := cast(^Descriptor)uintptr(boot.memory_map+offset)
		if d.kind != 7 { continue }
		for i in 0..<d.pages {
			address := d.physical+i*abi.PAGE
			if address >= abi.RAM_LIMIT { break }
			if display_page(boot.display, address) { continue }
			if address >= 0x10_0000 { release(address) }
		}
	}

	kernel_root = boot_frame()
	directory := boot_frame()
	kernel_pd = boot_frame()
	table(kernel_root)[0] = directory | PRESENT | WRITABLE
	table(directory)[0] = kernel_pd | PRESENT | WRITABLE
	for i in 0..<abi.RAM_LIMIT/(2<<20) {
		leaf := boot_frame()
		table(kernel_pd)[i] = leaf | PRESENT | WRITABLE
		for j in 0..<512 {
			address := u64(i*512+j)*abi.PAGE
			if address != 0 { table(leaf)[j] = address | PRESENT | WRITABLE | NX }
		}
	}
	for i in 0..<boot.kernel.count {
		s := boot.kernel.segments[i]
		for offset: u64 = 0; offset < s.memory_size; offset += abi.PAGE {
			address := s.address+offset
			direct_entry(address)^ = address | page_flags(s.flags)
		}
	}
	for &t in bundle_tables { t = boot_frame() }
	for offset: u64 = 0; offset < boot.bundle_size; offset += abi.PAGE {
		frame := boot.bundle+offset
		table(bundle_tables[offset>>21])[(offset>>12)&511] = frame | PRESENT | USER | NX
		direct_entry(frame)^ = frame | PRESENT | NX
	}
	load_tables(kernel_root)
}

page_flags :: proc "contextless" (flags: u64) -> u64 {
	bits := u64(PRESENT)
	if flags & abi.W != 0 { bits |= WRITABLE }
	if flags & abi.X == 0 { bits |= NX }
	return bits
}

new_space :: proc "contextless" (s: ^Space, root_task: bool) -> bool {
	if available_frames(s) < abi.SPACE_TABLES { return false }
	s.root = private_frame(s)
	s.directory = private_frame(s)
	s.user_pd = private_frame(s)
	s.leaves = private_frame(s)
	table(s.root)[0] = s.directory | BRANCH
	table(s.directory)[0] = kernel_pd | PRESENT | WRITABLE
	table(s.directory)[1] = s.user_pd | BRANCH
	table(s.user_pd)[0] = s.leaves | BRANCH
	if root_task {
		for leaf, i in bundle_tables { table(s.user_pd)[128+i] = leaf | BRANCH }
	}
	return true
}

map_page :: proc "contextless" (s: ^Space, address, flags, source, bytes: u64) -> bool {
	if address < abi.USER_BASE || address >= abi.USER_END || address%abi.PAGE != 0 ||
	   bytes > abi.PAGE || (flags != abi.R && flags != (abi.R|abi.W) && flags != (abi.R|abi.X)) {
		return false
	}
	entry := &table(s.leaves)[(address-abi.USER_BASE)>>12]
	if entry^ != 0 { return false }
	frame := private_frame(s)
	if frame == 0 { return false }
	if bytes > 0 {
		dest := cast([^]u8)uintptr(frame)
		src := cast([^]u8)uintptr(source)
		copy(dest[:bytes], src[:bytes])
	}
	if flags & abi.W == 0 { protect_alias(frame, false) }
	entry^ = frame | page_flags(flags) | USER
	return true
}

frame_at :: proc "contextless" (s: ^Space, address: u64) -> u64 {
	return table(s.leaves)[(address-abi.USER_BASE)>>12] & ADDRESS
}

// Check the complete cost before allocating anything. Only START can use
// these dedicated directory entries. MAP still accepts just image pages.
check_private :: proc "contextless" (pd: ^Table, pages: u64, available: int) -> int {
	if pages > abi.PRIVATE_MAX_PAGES { return abi.INVALID }
	count := abi.private_tables(int(pages))
	for entry in pd[PRIVATE_PD:PRIVATE_PD+count] {
		if entry != 0 { return abi.BUSY }
	}
	if available < abi.STACK_PAGES+2+int(pages)+count { return abi.NO_SPACE }
	return 0
}

// Admission and mapping run with interrupts masked. private_frame zeroes
// both the table and data pages and charges this child's reservation.
map_private :: proc "contextless" (s: ^Space, pages: int) -> bool {
	when MEMORY_TEST { if pages > 0 { private_attempts += 1 } }
	for i in 0..<abi.private_tables(pages) {
		pt := private_frame(s)
		if pt == 0 { return false }
		table(s.user_pd)[PRIVATE_PD+i] = pt|BRANCH|NX
		for &entry, j in table(pt)[:min(len(Table), pages-i*len(Table))] {
			when MEMORY_TEST {
				if private_attempts == 2 && i == 1 && j == 17 { return false }
			}
			page := private_frame(s)
			if page == 0 { return false }
			entry = page|BRANCH|NX
		}
	}
	return true
}

prepare_stack :: proc "contextless" (s: ^Space, startup: ^abi.Startup) -> bool {
	if available_frames(s) < abi.STACK_PAGES+2 { return false }
	for i in 1..=abi.STACK_PAGES {
		if !map_page(s, abi.STACK_TOP-u64(i)*abi.PAGE, abi.R|abi.W, 0, 0) { return false }
	}
	return map_page(s, abi.BUFFER, abi.R|abi.W, 0, 0) &&
	       map_page(s, abi.STARTUP, abi.R, u64(uintptr(startup)), size_of(abi.Startup))
}

destroy_space :: proc "contextless" (s: ^Space) {
	when abi.BULK { detach_objects(&bulk_store, s) }
	when abi.OBJECT_TEST { detach_objects(&probe_store, s) }
	when MEMORY_TEST {
		check := audit_private(s)
		defer verify_reclaim(check)
	}
	for entry in table(s.user_pd)[PRIVATE_PD:PRIVATE_PD+PRIVATE_TABLES] {
		if entry & PRESENT == 0 { continue }
		pt := entry & ADDRESS
		for page in table(pt)^ {
			if page & PRESENT != 0 { release(page & ADDRESS) }
		}
		release(pt)
	}
	// Display pages are PCI memory or pinned DMA. Release only their tables.
	for entry in table(s.user_pd)[DISPLAY_PD:DISPLAY_PD+DISPLAY_TABLES] {
		if entry&PRESENT != 0 { release(entry&ADDRESS) }
	}
	if pt := table(s.user_pd)[(abi.DEVICE_BASE-abi.USER_BASE)>>21]&ADDRESS; pt != 0 { release(pt) }
	for entry in table(s.leaves)^ {
		if entry & PRESENT == 0 { continue }
		frame := entry & ADDRESS
		if entry & WRITABLE == 0 { protect_alias(frame, true) }
		release(frame)
	}
	release(s.leaves)
	release(s.user_pd)
	release(s.directory)
	release(s.root)
	if r := s.reservation; r != nil {
		held_frames += r.limit - r.held
		r.held = r.limit
	}
	s^ = {}
}
