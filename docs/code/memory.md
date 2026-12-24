# Physical frames and virtual pages

A frame is 4 KiB of physical RAM. A page is a virtual range. A task and the kernel can access the same frame at different virtual addresses and with different permissions. Device addresses have a [separate reachability contract](../manual/10-devices-and-drivers.md#102-device-grants).

## [kernel/physical.odin](../../kernel/physical.odin)

### [`memory_init`](../../kernel/physical.odin)

[Classification](../../shared/abi/placement.odin) checks the complete descriptor buffer and sorts physical intervals. Validate the handoff and all loader reservations before drawing a page. A boot cursor skips low firmware, runtime ranges and scanout. It draws early allocations from conventional memory in physical order. Each draw advances past that frame permanently.

[`boot_mapping`](../../kernel/physical.odin) creates supervisor branches only when needed. The linked kernel keeps ELF permissions. Only the handoff and archive portions of the loader data retain read-only direct aliases. The other direct leaves cover admitted RAM. A second cursor counts and maps all candidate frames, including the early pages used for tables, without changing the allocation cursor.

Reserve one 64-bit slot per candidate, back the stack at virtual `0x20000000` and switch CR3. Only frames beyond the early cursor enter the free stack. A missing low table page, platform conflict or unsupported span prevents publication. The [translation test](../../tools/test_layout.py) walks actual physical tables while the display holds a read.

## [kernel/memory.odin](../../kernel/memory.odin)

### [`table`](../../kernel/memory.odin#L42)

Convert the physical base of an allocated table through the supervisor RAM mapping. Host unit tests use private pointers.

```odin
table :: proc "contextless" (frame: u64) -> ^Table {
	return cast(^Table)uintptr(ram_address(frame))
}
```

### [`alloc`](../../kernel/memory.odin#L56)

Respect global holds before popping. Shrink the unissued device prefix once general allocation reaches it. A tagged leaf returns its last data frame and leaves a shorter group in the preceding slot. Restore the writable supervisor alias before zeroing the frame.

```odin
alloc :: proc "contextless" () -> u64 {
	if free_count <= held_frames { return 0 }
	free_count -= 1
	unissued = min(unissued,free_count)
	frame := free_list[free_count]
	when abi.BULK || abi.OBJECT_TEST {
		if count := frame&(abi.PAGE-1); count != 0 {
			// Leave the plain table frame on top after the last page.
			free_list[free_count-1] = frame-1
			frame = table(frame&ADDRESS)[count-1]&ADDRESS
			protect_alias(frame, true)
		}
	}
	(cast(^Page)uintptr(ram_address(frame)))^ = {}
	return frame
}
```

### [`release`](../../kernel/memory.odin#L73)

The stack already has space for every possible return. A retired leaf uses one tagged entry and reserves the positions of the data frames it still describes. Device pins have permanently left this stack.

```odin
release :: proc "contextless" (frame: u64) {
	free_list[free_count] = frame
	free_count += 1
}
```

### [`boot_frame`](../../kernel/memory.odin#L78)

A failed essential allocation during bootstrap is fatal. An ordinary caller instead receives an allocation failure.

```odin
boot_frame :: proc "contextless" () -> u64 {
	frame := alloc()
	if frame == 0 { panic_kernel("insufficient boot memory") }
	return frame
}
```

### [`direct_entry`](../../kernel/memory.odin#L84)

Follow supervisor slot 256 from the permanent root. The physical page selects the other three indices. Callers supply a managed frame with an existing 4 KiB leaf.

```odin
direct_entry :: proc "contextless" (frame: u64) -> ^u64 {
	directory := table(kernel_root)[DIRECT_SLOT]&ADDRESS
	pd := table(directory)[frame>>30]&ADDRESS
	pt := table(table(pd)[frame>>21&511] & ADDRESS)
	return &pt[(frame >> 12)&511]
}
```

### [`protect_alias`](../../kernel/memory.odin#L91)

Changing the supervisor leaf cannot change the user grant. Check the leaf identity and invalidate its virtual address on this CPU. A read-only alias prevents kernel stores even with a different task’s CR3 active.

```odin
protect_alias :: proc "contextless" (frame: u64, writable: bool) {
	entry := direct_entry(frame)
	when ODIN_OS == .Freestanding {
		if entry^&(ADDRESS|PRESENT|USER|NX) != frame|PRESENT|NX { panic_kernel("invalid frame alias") }
	}
	if writable { entry^ |= WRITABLE } else { entry^ &~= WRITABLE }
	when ODIN_OS == .Freestanding { flush_page(ram_address(frame)) }
}
```

### [`page_flags`](../../kernel/memory.odin#L105)

Only a writable segment gets WRITABLE. Only executable segments omit NX. The caller validates the three supported recipes.

```odin
page_flags :: proc "contextless" (flags: u64) -> u64 {
	bits := u64(PRESENT)
	if flags & abi.W != 0 { bits |= WRITABLE }
	if flags & abi.X == 0 { bits |= NX }
	return bits
}
```

### [`new_space`](../../kernel/memory.odin#L112)

Consume four private table frames. Copy the supervisor RAM branch and share the low supervisor directory. The task’s image uses the private directory. Only init gets the boot archive.

```odin
new_space :: proc "contextless" (s: ^Space, root_task: bool) -> bool {
	if available_frames(s) < abi.SPACE_TABLES { return false }
	s.root = private_frame(s)
	s.directory = private_frame(s)
	s.user_pd = private_frame(s)
	s.leaves = private_frame(s)
	table(s.root)[0] = s.directory | BRANCH
	table(s.root)[DIRECT_SLOT] = table(kernel_root)[DIRECT_SLOT]
	table(s.directory)[0] = kernel_pd | PRESENT | WRITABLE
	table(s.directory)[1] = s.user_pd | BRANCH
	table(s.user_pd)[0] = s.leaves | BRANCH
	if root_task {
		for leaf, i in bundle_tables { table(s.user_pd)[128+i] = leaf | BRANCH }
	}
	return true
}
```

### [`map_page`](../../kernel/memory.odin#L129)

Check permissions, page alignment and available space before copying from a kernel-accessible source address. The physical destination needs a supervisor translation. Protect read-only aliases before publishing the leaf.

```odin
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
		dest := cast([^]u8)uintptr(ram_address(frame))
		src := cast([^]u8)uintptr(source)
		copy(dest[:bytes], src[:bytes])
	}
	if flags & abi.W == 0 { protect_alias(frame, false) }
	entry^ = frame | page_flags(flags) | USER
	return true
}
```

### [`frame_at`](../../kernel/memory.odin#L148)

Return a physical address for a known mapped page of the image window. [IPC](syscalls.md#buffer) converts this to a supervisor pointer before copying.

```odin
frame_at :: proc "contextless" (s: ^Space, address: u64) -> u64 {
	return table(s.leaves)[(address-abi.USER_BASE)>>12] & ADDRESS
}
```

### Private memory at launch

[`check_private` and `map_private`](../../kernel/memory.odin) preflight the full data and table cost for up to 1,024 pages. The assigned region starts at `0x40400000`.

### [`prepare_stack`](../../kernel/memory.odin#L184)

The private allocation needs 16 stack pages plus the buffer and startup pages. Leave a guard before the growing stack.

```odin
prepare_stack :: proc "contextless" (s: ^Space, startup: ^abi.Startup) -> bool {
	if available_frames(s) < abi.STACK_PAGES+2 { return false }
	for i in 1..=abi.STACK_PAGES {
		if !map_page(s, abi.STACK_TOP-u64(i)*abi.PAGE, abi.R|abi.W, 0, 0) { return false }
	}
	return map_page(s, abi.BUFFER, abi.R|abi.W, 0, 0) &&
	       map_page(s, abi.STARTUP, abi.R, u64(uintptr(startup)), size_of(abi.Startup))
}
```

### [`destroy_space`](../../kernel/memory.odin#L193)

Detach protected objects before recycling the task’s private pages. An outstanding display read can keep the old object alive. Reclaim the page tables for register, display and DMA mappings while leaving uncertain device pins quarantined. Return the reservation’s remaining allowance before clearing the space.

```odin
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
```

### [`load_tables`](../../kernel/memory.odin#L6)

Activates a page-table hierarchy by copying its physical root address from `RDI` into `CR3` in `arch/x86_64/cpu.asm` [lines 106–108](../../arch/x86_64/cpu.asm#L106-L108). `memory_init` makes the first switch. `finish` uses this same stub to leave a dying task's address space before freeing its tables.

```nasm
load_tables:
    mov cr3, rdi
    ret
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L106)

### [`flush_context`](../../kernel/memory.odin#L7)

[Reload the current CR3](../../arch/x86_64/cpu.asm#L109-L112) to invalidate a multi-page object on the active CPU. User entries are non-global and this profile uses no PCIDs. The current root can be the kernel root during exit.

### [`flush_page`](../../kernel/memory.odin#L8)

Discards the current CPU's cached translation for one virtual address. In `arch/x86_64/cpu.asm` [lines 113–115](../../arch/x86_64/cpu.asm#L113-L115), `invlpg [rdi]` names the page containing the argument. `protect_alias` passes the frame address because the affected supervisor mapping is an direct mapping.

```nasm
flush_page:
    invlpg [rdi]
    ret
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L113)

### Entry bits

```odin
PRESENT :: 1
WRITABLE :: 2
USER :: 4
NX :: u64(1)<<63
ADDRESS :: u64(0x000f_ffff_ffff_f000)
BRANCH :: PRESENT | WRITABLE | USER
```

| Symbol | Meaning |
| --- | --- |
| [`PRESENT`](../../kernel/memory.odin#L11) | Bit 0 marks an installed mapping. The zero-filled leaf tables start with every entry absent. |
| [`WRITABLE`](../../kernel/memory.odin#L12) | Bit 1 permits stores. `protect_alias` toggles this bit alone in the supervisor's direct mapping. |
| [`USER`](../../kernel/memory.odin#L13) | Bit 2 allows user access only when all levels on the translation path permit it. The shared kernel branch deliberately omits it. |
| [`NX`](../../kernel/memory.odin#L14) | Bit 63 prevents execution. `u64(1)` puts the shift in a 64-bit value. `setup_cpu` enables this feature before switching tables. |
| [`ADDRESS`](../../kernel/memory.odin#L15) | Mask for the physical base in bits 12 through 51. Removes low permission bits and the high no-execute bit before treating an entry as an address. |
| [`BRANCH`](../../kernel/memory.odin#L16) | Present, writable and user-accessible bits for an intermediate table entry. The final leaf can further restrict access. |

### Frame ownership

| Record | Role |
|---|---|
| [`Space`](../../kernel/memory.odin) | Four physical table bases and an optional private reservation. |
| [`physical_map`](../../kernel/physical.odin) | Stable validated address ranges. Recheck live claims separately. |
| `free_list`, `free_count` | Backed stack and number of available frames, including held frames and tagged data groups. |
| `unissued` | Length of the original sorted prefix still available for device checks. A returned CPU frame never grows this prefix. |
| [`held_frames`](../../kernel/reservation.odin) | Free capacity promised to reservations and outstanding work. |
| [`paired_hold`](../../kernel/paired_budget.odin) | Bounded share of global holds for the remaining trusted hardware minima. |
| [`kernel_root`, `kernel_pd`](../../kernel/memory.odin) | Permanent supervisor root and shared low page directory. |

[Back to the function index](README.md)
