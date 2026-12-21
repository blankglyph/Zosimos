# Physical frames and virtual pages

A frame is 4 KiB of physical RAM. A virtual page is a 4 KiB range in a task's address space. The low supervisor mapping lets the kernel access a physical frame using the same number as its virtual address. A task can see the same bytes at a different address with different permissions.

## [kernel/memory.odin](../../kernel/memory.odin)

### [`memory_init`](../../kernel/memory.odin#L74)

Turns the final firmware memory map into a stack of available frames, builds the supervisor mappings shared by all tasks and activates the kernel's page tables. It runs once, before `bootstrap`.

**[Lines 75–89](../../kernel/memory.odin#L75-L89)** check that each record fits a `Descriptor`, the map ends on a record boundary and the map and archive fit their buffers. The first comparison also rules out a zero stride before the remainder operation. The loop advances by `boot.stride` because firmware may use larger records. Only type 7, conventional memory, contributes frames in `[1 MiB, 256 MiB)`. The loader's allocations and all pages intersecting the optional display buffer stay reserved.

```odin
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
```

**[Lines 92–104](../../kernel/memory.odin#L92-L104)** build a four-level identity map. Each outer iteration covers 512 pages, or 2 MiB. `address != 0` leaves the null page absent. Other pages begin writable and non-executable, accessible only to the supervisor.

```odin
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
```

**[Lines 105–111](../../kernel/memory.odin#L105-L111)** replace these default permissions for the kernel's own ELF segments. For example, code must be executable again before switching to this root.

```odin
for i in 0..<boot.kernel.count {
	s := boot.kernel.segments[i]
	for offset: u64 = 0; offset < s.memory_size; offset += abi.PAGE {
		address := s.address+offset
		direct_entry(address)^ = address | page_flags(s.flags)
	}
}
```

**[Lines 112–117](../../kernel/memory.odin#L112-L117)** prepare two leaf tables for up to 4 MiB of archive data. Each archive page gets a read-only, non-executable user entry and a read-only supervisor alias. Only `new_space(..., true)` connects the user entries to a task.

```odin
for &t in bundle_tables { t = boot_frame() }
for offset: u64 = 0; offset < boot.bundle_size; offset += abi.PAGE {
	frame := boot.bundle+offset
	table(bundle_tables[offset>>21])[(offset>>12)&511] = frame | PRESENT | USER | NX
	direct_entry(frame)^ = frame | PRESENT | NX
}
```

**[Line 118](../../kernel/memory.odin#L118)** loads the finished root into CR3. From now on the CPU uses these mappings until another root is selected.

```odin
load_tables(kernel_root)
```

### [`table`](../../kernel/memory.odin#L35)

Views a page-table frame as a pointer to 512 64-bit entries. `uintptr(frame)` carries the address into the pointer cast. This works because the kernel can address low physical RAM directly. Callers supply an aligned frame base with any entry flags already removed.

```odin
table :: proc "contextless" (frame: u64) -> ^Table {
	return cast(^Table)uintptr(frame)
}
```

### [`alloc`](../../kernel/memory.odin#L39)

Pops one free physical frame and clears all 4,096 bytes. Ordinary allocation returns zero once all remaining frames are held for reserved tasks. Zero is unambiguous because `memory_init` excludes low memory.

**[Lines 39–45](../../kernel/memory.odin#L39-L45)** decrement the count before indexing so the old last element becomes the result. The cast treats that address as a whole `Page`. Assigning `{}` through `^` clears its contents, so a reused page starts with no old data or present page-table entries.

```odin
alloc :: proc "contextless" () -> u64 {
	if free_count <= held_frames { return 0 }
	free_count -= 1
	frame := u64(free_list[free_count])
	(cast(^Page)uintptr(frame))^ = {}
	return frame
}
```

### [`release`](../../kernel/memory.odin#L47)

Pushes a frame base onto `free_list` at the first unused position, then increases `free_count`. A 32-bit address is sufficient within `RAM_LIMIT`. Callers must return each owned frame only once and restore write access before reuse. Clearing the contents is `alloc`'s job.

```odin
release :: proc "contextless" (frame: u64) {
	free_list[free_count] = u32(frame)
	free_count += 1
}
```

### [`boot_frame`](../../kernel/memory.odin#L52)

Obtains a zeroed frame for an indispensable boot-time table. If `alloc` returns zero, `panic_kernel` stops boot with `insufficient boot memory`. This lets `memory_init` use the returned address immediately without checking each table allocation separately.

```odin
boot_frame :: proc "contextless" () -> u64 {
	frame := alloc()
	if frame == 0 { panic_kernel("insufficient boot memory") }
	return frame
}
```

### [`direct_entry`](../../kernel/memory.odin#L58)

Returns a pointer to the entry that maps a physical frame at the same address in the supervisor region. Changing `entry^` therefore edits the mapping shared by every task.

```odin
direct_entry :: proc "contextless" (frame: u64) -> ^u64 {
	pt := table(table(kernel_pd)[frame >> 21] & ADDRESS)
	return &pt[(frame >> 12)&511]
}
```

- `frame >> 21` selects the 2 MiB region in `kernel_pd`. The `ADDRESS` mask removes flags from that directory entry to find its leaf table.
- `(frame >> 12) & 511` drops the 12-bit page offset and keeps the next nine bits, selecting one of 512 entries.

For example, `0x00403000` selects directory entry 2 and leaf entry 3. The returned pointer refers to the mapping record, separate from the bytes stored at that address.

### [`protect_alias`](../../kernel/memory.odin#L63)

Changes whether the kernel can write to a frame through the low identity mapping. A read-only user page has another route to its bytes through that mapping, so the kernel protects both routes.

On **[lines 63–67](../../kernel/memory.odin#L63-L67)**, `|= WRITABLE` sets just the write bit and `&~= WRITABLE` clears it. `flush_page(frame)` makes the CPU discard its cached translation for the alias. `map_page` applies protection after copying. `destroy_space` lifts it before the next allocation must zero the frame.

```odin
protect_alias :: proc "contextless" (frame: u64, writable: bool) {
	entry := direct_entry(frame)
	if writable { entry^ |= WRITABLE } else { entry^ &~= WRITABLE }
	when ODIN_OS == .Freestanding { flush_page(frame) }
}
```

### [`page_flags`](../../kernel/memory.odin#L121)

Converts ELF permissions to x86 leaf bits. Every result starts `PRESENT`. ELF `W` adds `WRITABLE`, and absence of `X` adds `NX` because the hardware expresses execution permission in the negative.

```odin
page_flags :: proc "contextless" (flags: u64) -> u64 {
	bits := u64(PRESENT)
	if flags & abi.W != 0 { bits |= WRITABLE }
	if flags & abi.X == 0 { bits |= NX }
	return bits
}
```

For example, RX produces only `PRESENT` and RW produces `PRESENT | WRITABLE | NX`. The caller validates the allowed combinations and adds `USER` when mapping a user page.

### [`new_space`](../../kernel/memory.odin#L128)

Creates a task's four private page-table frames. The [capacity check](../../kernel/reservation.odin#L50-L62) counts the task’s own remaining reservation or the unreserved free frames. If fewer than four are available, it returns false before allocating anything. Each `private_frame` drawn from a reservation reduces both its remaining balance and `held_frames`. The task starts with no private image or stack pages.

**[Lines 129–135](../../kernel/memory.odin#L129-L135)** link the root to its next table. Entry 0 of that table connects the shared supervisor directory without the user bit. Even though the higher branch permits user access, this level blocks it for the entire low mapping.

```odin
if available_frames(s) < abi.SPACE_TABLES { return false }
s.root = private_frame(s)
s.directory = private_frame(s)
s.user_pd = private_frame(s)
s.leaves = private_frame(s)
table(s.root)[0] = s.directory | BRANCH
table(s.directory)[0] = kernel_pd | PRESENT | WRITABLE
```

**[Lines 136–137](../../kernel/memory.odin#L136-L137)** use entry 1 for the region beginning at 1 GiB (`USER_BASE`). Entry 0 of that directory connects the task's own 512 leaf entries, covering exactly 2 MiB.

```odin
table(s.directory)[1] = s.user_pd | BRANCH
table(s.user_pd)[0] = s.leaves | BRANCH
```

**[Lines 138–140](../../kernel/memory.odin#L138-L140)** give the root task access to the archive. The difference between `BUNDLE` and `USER_BASE` is 256 MiB. Dividing by 2 MiB explains directory indices `128` and `129`.

```odin
if root_task {
	for leaf, i in bundle_tables { table(s.user_pd)[128+i] = leaf | BRANCH }
}
```

### [`map_page`](../../kernel/memory.odin#L144)

Installs one private 4 KiB user page in a space under construction. The new frame receives `bytes` bytes from `source` and the rest stays zero. A source of zero is fine when `bytes` is zero.

**[Lines 145–152](../../kernel/memory.odin#L145-L152)** check alignment, address range, copy length and the three allowed permissions. Subtracting `USER_BASE` and shifting by 12 gives the page index. An occupied entry or an empty free list returns false without replacing a mapping.

```odin
if address < abi.USER_BASE || address >= abi.USER_END || address%abi.PAGE != 0 ||
   bytes > abi.PAGE || (flags != abi.R && flags != (abi.R|abi.W) && flags != (abi.R|abi.X)) {
	return false
}
entry := &table(s.leaves)[(address-abi.USER_BASE)>>12]
if entry^ != 0 { return false }
frame := private_frame(s)
if frame == 0 { return false }
```

**[Lines 153–157](../../kernel/memory.odin#L153-L157)** copy just the requested prefix into the zeroed frame. A 600-byte final chunk therefore leaves 3,496 zero bytes. The caller must supply a readable source for the requested count.

```odin
if bytes > 0 {
	dest := cast([^]u8)uintptr(frame)
	src := cast([^]u8)uintptr(source)
	copy(dest[:bytes], src[:bytes])
}
```

**[Lines 158–160](../../kernel/memory.odin#L158-L160)** remove write access through the kernel alias for read-only pages, then install the physical base, translated permission bits and `USER` in the leaf.

```odin
if flags & abi.W == 0 { protect_alias(frame, false) }
entry^ = frame | page_flags(flags) | USER
return true
```

This helper also builds the stack and startup pages. The narrower image limit for requests from `init` is enforced in the `SYS_MAP` branch of `syscall`.

### [`frame_at`](../../kernel/memory.odin#L163)

Finds the physical frame backing an address in a task's private 2 MiB window. Subtracting `USER_BASE` and shifting right by 12 selects the page. `& ADDRESS` strips flags, including `NX`. The result is the page base even when the input points into its middle.

```odin
frame_at :: proc "contextless" (s: ^Space, address: u64) -> u64 {
	return table(s.leaves)[(address-abi.USER_BASE)>>12] & ADDRESS
}
```

The caller must already know the address is in range and mapped. `buffer` uses this with the fixed message page of a running task.

### Private memory at launch

[`check_private`](../../kernel/memory.odin#L169) checks a maximum of 1,024 pages before converting the count to an integer. It rejects occupied directory slots and checks the available budget for the stack, message page, startup record, private pages and one leaf table per 512 private pages, rounded up.

Once stack setup succeeds, [`map_private`](../../kernel/memory.odin#L181) uses the same reservation to allocate zeroed tables and data at `0x40400000`. The kernel keeps interrupts masked throughout the check and allocation. The pages are user-writable and non-executable. Unused entries remain absent. [MAP](syscalls.md) still accepts image addresses only.

### [`prepare_stack`](../../kernel/memory.odin#L199)

Adds the stack, writable message page and read-only startup record to a task. First checks for 18 free frames, covering 16 stack pages plus the two fixed pages.

**[Lines 201–203](../../kernel/memory.odin#L201-L203)** start at one because `STACK_TOP` itself is the beginning of `BUFFER`. Subtracting successive page sizes maps downward. The page at `IMAGE_LIMIT` stays absent as a guard below the stack.

```odin
for i in 1..=abi.STACK_PAGES {
	if !map_page(s, abi.STACK_TOP-u64(i)*abi.PAGE, abi.R|abi.W, 0, 0) { return false }
}
```

**[Lines 204–205](../../kernel/memory.odin#L204-L205)** create an empty message page, then copy just `size_of(abi.Startup)` bytes into a separate page. A failed mapping returns false. Partial mappings remain owned by the space until the failed build is discarded.

```odin
return map_page(s, abi.BUFFER, abi.R|abi.W, 0, 0) &&
       map_page(s, abi.STARTUP, abi.R, u64(uintptr(startup)), size_of(abi.Startup))
```

### [`destroy_space`](../../kernel/memory.odin#L208)

Returns a task's private frames and page tables to the allocator. The caller must already be running on different tables. `finish` explicitly switches to `kernel_root` first. The kernel detaches any mapped bulk objects, then frees each present private launch page and its leaf table. [Device mappings](../../kernel/memory.odin#L223-L227) have their own page tables. Release those tables without returning the device pages to the RAM allocator.

**[Lines 228–233](../../kernel/memory.odin#L228-L233)** visit only present entries in the private leaf table. For each read-only page, restore write access to the identity mapping so a later `alloc` can clear it. Then release the frame.

```odin
for entry in table(s.leaves)^ {
	if entry & PRESENT == 0 { continue }
	frame := entry & ADDRESS
	if entry & WRITABLE == 0 { protect_alias(frame, true) }
	release(frame)
}
```

**[Lines 234–242](../../kernel/memory.odin#L234-L242)** release the four private table frames, restore any reservation to its full limit and clear the `Space` record. Shared kernel and archive tables are outside this ownership chain and stay in use.

```odin
release(s.leaves)
release(s.user_pd)
release(s.directory)
release(s.root)
if r := s.reservation; r != nil {
	held_frames += r.limit - r.held
	r.held = r.limit
}
s^ = {}
```

### [`load_tables`](../../kernel/memory.odin#L6)

Activates a page-table hierarchy by copying its physical root address from `RDI` into `CR3` in `arch/x86_64/cpu.asm` [lines 106–108](../../arch/x86_64/cpu.asm#L106-L108). `memory_init` makes the first switch. `finish` uses this same stub to leave a dying task's address space before freeing its tables.

```nasm
load_tables:
    mov cr3, rdi
    ret
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L106)

### [`flush_page`](../../kernel/memory.odin#L7)

Discards the current CPU's cached translation for one virtual address. In `arch/x86_64/cpu.asm` [lines 109–111](../../arch/x86_64/cpu.asm#L109-L111), `invlpg [rdi]` names the page containing the argument. `protect_alias` passes the frame address because the affected supervisor mapping is an identity mapping.

```nasm
flush_page:
    invlpg [rdi]
    ret
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L109)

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
| [`PRESENT`](../../kernel/memory.odin#L10) | Bit 0 marks an installed mapping. The zero-filled leaf tables start with every entry absent. |
| [`WRITABLE`](../../kernel/memory.odin#L11) | Bit 1 permits stores. `protect_alias` toggles this bit alone in the supervisor's identity mapping. |
| [`USER`](../../kernel/memory.odin#L12) | Bit 2 allows user access only when all levels on the translation path permit it. The shared kernel branch deliberately omits it. |
| [`NX`](../../kernel/memory.odin#L13) | Bit 63 prevents execution. `u64(1)` puts the shift in a 64-bit value. `setup_cpu` enables this feature before switching tables. |
| [`ADDRESS`](../../kernel/memory.odin#L14) | Mask for the physical base in bits 12 through 51. Removes low permission bits and the high no-execute bit before treating an entry as an address. |
| [`BRANCH`](../../kernel/memory.odin#L15) | Present, writable and user-accessible bits for an intermediate table entry. The final leaf can further restrict access. |

### Frame ownership

```odin
Page :: [abi.PAGE]u8
Table :: [512]u64
PRIVATE_PD :: (abi.PRIVATE_BASE-abi.USER_BASE) >> 21
PRIVATE_TABLES :: abi.PRIVATE_MAX_PAGES / len(Table)
#assert(len(Table) == abi.LEAF_PAGES && PRIVATE_TABLES*len(Table) == abi.PRIVATE_MAX_PAGES)
Space :: struct {
	root, directory, user_pd, leaves: u64,
	reservation: ^Reservation,
}
Descriptor :: struct {
	kind, physical, virtual, pages, attributes: u64,
}

free_list: [abi.RAM_LIMIT / abi.PAGE]u32
free_count: int
kernel_root, kernel_pd: u64
bundle_tables: [2]u64
```

| Symbol | Meaning |
| --- | --- |
| [`Page`](../../kernel/memory.odin#L17) | Array of 4,096 bytes. Assigning `{}` through a pointer to this array clears the whole frame in one Odin statement. |
| [`Table`](../../kernel/memory.odin#L18) | One frame interpreted as 512 entries of 8 bytes each. At the leaf level that describes 512 × 4 KiB, or 2 MiB. |
| [`Space`](../../kernel/memory.odin#L22) | Holds the physical addresses of the four private page tables owned by a task. `new_space` creates them and `destroy_space` releases them. Kernel and archive mappings can point to shared tables elsewhere. |
| [`Space.root`](../../kernel/memory.odin#L23) | Physical address of the top-level table loaded into CR3 when the scheduler resumes this task. |
| [`Space.directory`](../../kernel/memory.odin#L23) | Second-level table. Its first entry connects the low supervisor map and its second connects the task's user directory. |
| [`Space.user_pd`](../../kernel/memory.odin#L23) | Directory for the 1 GiB region beginning at `USER_BASE`. Slot 0 points to private leaves. Slots 128 and 129 also connect the archive for `init`. |
| [`Space.reservation`](../../kernel/memory.odin#L24) | Optional frame budget held across launch attempts and restored on teardown. |
| [`Space.leaves`](../../kernel/memory.odin#L23) | Leaf table for the private 2 MiB window. Its entries own frames for the image, stack, message and startup pages. |
| [`Descriptor`](../../kernel/memory.odin#L26) | View of the prefix of one x64 firmware memory descriptor. The first 64-bit slot spans the type and padding. `memory_init` reads these fields and advances by the firmware's reported stride. |
| [`Descriptor.kind`](../../kernel/memory.odin#L27) | First 64-bit slot including the memory type and padding. This code compares the entire word to 7 to select conventional memory. |
| [`Descriptor.physical`](../../kernel/memory.odin#L27) | First physical byte of the region. The allocator adds `i * abi.PAGE` to enumerate frame bases. |
| [`Descriptor.virtual`](../../kernel/memory.odin#L27) | Firmware's virtual-start field. The kernel builds its own mappings and uses the physical start. |
| [`Descriptor.pages`](../../kernel/memory.odin#L27) | Count of 4 KiB frames in this region. The inner loop can stop earlier at `RAM_LIMIT`. |
| [`Descriptor.attributes`](../../kernel/memory.odin#L27) | Firmware attribute bits. This allocator selects by memory type and physical range without consulting this field. |
| [`free_list`](../../kernel/memory.odin#L30) | Stack of available physical frame bases. Its 65,536 positions can represent every 4 KiB frame below 256 MiB. Only the first `free_count` entries are live. |
| [`free_count`](../../kernel/memory.odin#L31) | Number of free frames and index of the next push. `alloc` decrements before reading. `release` increments after writing. |
| [`kernel_root`](../../kernel/memory.odin#L32) | Physical root of the kernel-only tables. Used after early initialization and during teardown when the current task's own tables are about to be freed. |
| [`kernel_pd`](../../kernel/memory.odin#L32) | Shared directory for the first 256 MiB of identity mappings. `direct_entry` indexes this directory by groups of 2 MiB. |
| [`bundle_tables`](../../kernel/memory.odin#L33) | Two leaf-table frame addresses for the boot archive. The root task connects them at `BUNDLE`. They remain reserved across child creation and exit. |

[Back to the function index](README.md)
