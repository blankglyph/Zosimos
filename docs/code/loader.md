# From firmware to the kernel

Start at `efi_main` for the order of events. The loader has two jobs before it gives up firmware services. It must map the kernel at its linked virtual addresses and leave enough information for the kernel to build the first user task.

## [loader/main.odin](../../loader/main.odin)

### [`efi_main`](../../loader/main.odin#L80)

Opens the UEFI application’s own volume. [Early allocations](../../loader/main.odin) include separate input, archive, handoff, descriptor and table buffers. Each successful allocation has a matching return on failure.

[`read_set`](../../loader/main.odin#L51-L74) checks the ELF against the destination range and the archive against its CRC32. In the [paired build](../../tools/bundle.py) the kernel and archive must also match the two digests in the EFI image. The loader validates essential service executables before accepting the set. Both attempts use the same volume and staging pages. Only after verification does the loader parse init and copy the kernel segments.

```odin
capture_origin(bs, source, &b.origin)
if problem := read_set(bs, root, b, raw, RAW_BYTES, KERNEL_BYTES, false); problem != "" {
	when abi.OFFLINE_KIT {
		log(problem)
		log("\r\n")
		if second := read_set(bs, root, b, raw, RAW_BYTES, KERNEL_BYTES, true); second != "" {
			return fail(second, .No_Set)
		}
		boot_status(.Recovery_Set)
	} else { return fail(problem) }
}
confirm_origin(bs, source, &b.origin)
root.close(root)
root = nil
init_base, init_size := image.find(bundle, b.bundle_size, transmute([]u8)string("init"))
if !image.parse(init_base, init_size, abi.USER_BASE, abi.IMAGE_LIMIT, &b.init) {
	return fail("invalid init ELF")
}
```

[`place_kernel`](../../loader/placement.odin) tries the whole segment, reducing the request on shortage. Each recorded run binds a linked virtual interval to physical backing. Copy only the file bytes belonging to that run, then zero the remainder. On any later error `release_kernel` returns all recorded runs in reverse order.

[`transition`](../../loader/placement.odin) checks [the complete layout](../../shared/abi/placement.odin) and builds temporary supervisor mappings, including the jump page and early RAM for kernel tables. Duplicate translations and table exhaustion fail before firmware exit.

The [GOP lookup](../../loader/graphics.odin) copies the first available protocol's active linear mode before the final memory map. See [display discovery](../manual/03-boot.md#36-display-discovery) for accepted layouts and headless behavior.

On the paired path, an [early memory map](../../loader/main.odin#L106-L118) estimates the number of transition table pages. The loader records the size of that allocation in [`Boot.table_pages`](../../shared/abi/abi.odin#L36).

[Lines 145–169](../../loader/main.odin#L145-L169) take the final memory map. Each attempt resets its capacity before requesting a fresh key. The ACPI reader uses the existing firmware mappings without allocating or calling firmware. A stale key causes a retry, up to three attempts total.

After a successful exit, the GPU grid checks [processor features and control state](../../loader/entry.asm#L69-L97) before switching page tables. Failure here reports the CPU stage and halts because firmware services have ended. On success, [`enter_kernel`](#enter_kernel) jumps to the ELF entry with the supervisor address of the populated `abi.Boot` record.

### [`reserve`](../../loader/main.odin#L35)

Asks UEFI for a contiguous block below the 256 MiB early placement limit. Returns its physical base, or zero on allocation failure.

On **[lines 35–40](../../loader/main.odin#L35-L40)**, `address` starts as the highest permitted byte. Allocation mode `1` lets firmware replace it with a suitable base. Type `2` keeps this loader data out of the kernel's free list. Integer division in `(bytes+4095)/4096` rounds a partial page up. For example, 4,097 bytes require two pages.

```odin
reserve :: proc "contextless" (bs: ^Boot_Services, bytes: u64) -> u64 {
	address: u64 = abi.BOOT_LIMIT-1
	if bs.allocate(1, 2, pages_for(bytes), &address) != 0 { return 0 }
	if !abi.boot_extent(address, pages_for(bytes)*abi.PAGE) { bs.free(address, pages_for(bytes)); return 0 }
	return address
}
```

### [`fail`](../../loader/main.odin#L23)

Prints `loader: `, the supplied reason and a serial line ending. The return value `0x8000_0000_0000_0001` has the x64 UEFI error bit set and code 1. Each `return fail(...)` in `efi_main` both records the specific cause on COM1 and ends that boot attempt.

```odin
fail :: proc "contextless" (reason: string, stage: abi.Boot_Stage = .Load_Failed) -> u64 {
	when abi.GPU_GRID { boot_status(stage) }
	log("loader: ")
	log(reason)
	log("\r\n")
	return 0x8000_0000_0000_0001
}
```

### [`log`](../../loader/main.odin#L20)

Sends the bytes of an early boot message to `putc`. `transmute([]u8)s` views the existing string as bytes without allocating a copy. The caller supplies any `\r\n`. This path can report a failure even if the boot volume never opened.

```odin
log :: proc "contextless" (s: string) {
	for c in transmute([]u8)s { putc(c) }
}
```

### [`putc`](../../loader/main.odin#L13)

Writes one diagnostic byte directly to COM1. In `loader/entry.asm` [lines 14–18](../../loader/entry.asm#L14-L18), the Win64 argument arrives in `CL`. The stub moves it to `AL`, puts port `0x3f8` in `DX` and executes `out dx, al`. This early path assumes a usable UART and does no readiness polling.

```nasm
putc:
    mov al, cl
    mov dx, 0x3f8
    out dx, al
    ret
```

[Assembly implementation](../../loader/entry.asm#L14)

### [`enter_kernel`](../../loader/main.odin#L17)

Transfers control from the Win64 loader to the System V kernel entry. This call never returns.

The [entry stub](../../loader/entry.asm#L33-L66) masks interrupts and clears the direction flag. It moves the linked entry from RCX to R10 and the handoff pointer from RDX to RDI, then enables NX and write protection and clears inherited global translations.

On the paired build, R9 selects one of two fixed jump sites. [`jump_site`](../../loader/placement.odin#L97) chooses a page outside the kernel's linked ranges. Only that page needs an identity mapping across `mov cr3, r8`. The following `jmp r10` needs no access to the old stack. The kernel’s [`_start`](assembly.md#_start) installs its linked stack before calling Odin.

## [loader/uefi.odin](../../loader/uefi.odin)

### [`volume`](../../loader/uefi.odin#L48)

Finds the root directory of the device that supplied this running loader. Returns a `^File` that `efi_main` later closes, or `nil` at the first failed lookup.

**[Lines 49–54](../../loader/uefi.odin#L49-L54)** request the Loaded Image protocol using the application handle and `loaded_id`. The returned pointer describes this image. Its `device` field identifies the boot device.

```odin
loaded_id := Guid{0x5b1b31a1, 0x9562, 0x11d2, {0x8e,0x3f,0,0xa0,0xc9,0x69,0x72,0x3b}}
fs_id := Guid{0x964e5b22, 0x6459, 0x11d2, {0x8e,0x39,0,0xa0,0xc9,0x69,0x72,0x3b}}
li, fs: rawptr
root: ^File
if bs.handle_protocol(handle, &loaded_id, &li) != 0 || li == nil { return nil }
device := (cast(^Loaded_Image)li).device
```

**[Lines 55–56](../../loader/uefi.odin#L55-L56)** request the Simple File System protocol from that device with the second GUID. The cast gives the returned pointer a table of callable methods.

```odin
if device == nil || bs.handle_protocol(device, &fs_id, &fs) != 0 || fs == nil { return nil }
system := cast(^File_System)fs
```

**[Line 57](../../loader/uefi.odin#L57)** passes the filesystem as its own first argument. `&root` lets firmware write back a directory handle, which `read_file` can open names relative to.

```odin
if system.open_volume(system, &root) != 0 { return nil }
source^ = device
return root
```

The source handle stays in the loader. [Origin capture](../../loader/origin.odin) walks length-delimited nodes up to the record limit, requires one complete path and checks the whole-disk parent on a partition. LocateDevicePath may consume just a prefix. The loader requires the remaining pointer at the end node and checks the parent’s own path. It repeats the observation after the reads and invalidates a changed result. Only the [bounded record](../manual/03-boot.md#boot-origin-evidence) crosses the handoff.

### [`read_file`](../../loader/uefi.odin#L62)

Reads a complete boot file into the caller's buffer at `address`. Returns its size in bytes. Zero covers open or read failure, an empty file and a file larger than `capacity`.

**[Lines 63–66](../../loader/uefi.odin#L63-L66)** widen the short ASCII filenames used here into a zero-initialized array of 32 UTF-16 code units. The unused slot after the name supplies the terminator. Mode `1` opens for reading.

```odin
path: [32]u16
for c, i in name { path[i] = u16(c) }
f: ^File
if root.open(root, &f, &path[0], 1, 0) != 0 { return 0 }
```

**[Lines 67–68](../../loader/uefi.odin#L67-L68)** use `n` in both directions. It starts as the maximum byte count and comes back as the number read.

```odin
n := capacity
status := f.read(f, &n, rawptr(uintptr(address)))
```

**[Lines 69–74](../../loader/uefi.odin#L69-L74)** ask for one extra byte into a separate variable and close the file. If the buffer filled exactly and the file ended, `remaining` becomes zero. A value of one means the first read left data behind, so the prefix is rejected.

```odin
extra: u8
remaining: u64 = 1
trailing := f.read(f, &remaining, &extra)
f.close(f)
if status != 0 || trailing != 0 || remaining != 0 { return 0 }
return n
```

### Protocol and file handles

```odin
Guid :: struct { a: u32, b, c: u16, d: [8]u8 }
Loaded_Image :: struct {
	revision: u32,
	parent, system, device: rawptr,
}
File :: struct {
	revision: u64,
	open: proc "c" (self: ^File, file: ^^File, name: ^u16, mode, attributes: u64) -> u64,
	close: proc "c" (self: ^File) -> u64,
	delete: rawptr,
	read: proc "c" (self: ^File, count: ^u64, data: rawptr) -> u64,
}
File_System :: struct {
	revision: u64,
	open_volume: proc "c" (self: ^File_System, root: ^^File) -> u64,
}
```

| Symbol | Meaning |
| --- | --- |
| [`Guid`](../../loader/uefi.odin#L4) | A 16-byte identifier used to request a specific firmware interface. `volume` constructs one for the loaded image and one for the filesystem. |
| [`Guid.a`](../../loader/uefi.odin#L4) | First 32-bit component of the protocol identifier. It distinguishes the two GUIDs used in `volume` along with the remaining fields. |
| [`Guid.b`](../../loader/uefi.odin#L4) | Second component, stored as a 16-bit value after `a`. |
| [`Guid.c`](../../loader/uefi.odin#L4) | Third component, a 16-bit value just before the eight literal bytes. |
| [`Guid.d`](../../loader/uefi.odin#L4) | Final eight bytes in protocol order. They complete the 128-bit identifier passed to `handle_protocol`. |
| [`Loaded_Image`](../../loader/uefi.odin#L5) | Leading fields of the firmware's description of the running EFI application. `volume` reads through `device` and needs no later fields. |
| [`Loaded_Image.revision`](../../loader/uefi.odin#L6) | Protocol revision. The following pointer fields use the x64 layout with padding after this 32-bit word. |
| [`Loaded_Image.parent`](../../loader/uefi.odin#L7) | Handle for the application that loaded this image. The loader skips it when selecting the boot device. |
| [`Loaded_Image.system`](../../loader/uefi.odin#L7) | Firmware system table pointer. `efi_main` already receives a system table as an argument. |
| [`Loaded_Image.device`](../../loader/uefi.odin#L7) | Handle of the device from which this application was loaded. Used for the filesystem protocol lookup. |
| [`File`](../../loader/uefi.odin#L9) | Leading methods of a UEFI file or directory handle. A method takes its owning handle as the first argument. The loader uses the root to open files and reads from the returned handles. |
| [`File.revision`](../../loader/uefi.odin#L10) | File protocol revision at the start of the method table. |
| [`File.open`](../../loader/uefi.odin#L11) | Opens a name relative to `self`. `read_file` passes mode 1 for reading and `&f` so firmware can return a new handle. |
| [`File.close`](../../loader/uefi.odin#L12) | Releases an open handle. `read_file` closes each file after both reads. `efi_main` closes the root after reading the bundle and checksum. |
| [`File.delete`](../../loader/uefi.odin#L13) | Unused method slot between close and read. Keeping this pointer in the layout places `read` at the firmware's expected offset. |
| [`File.read`](../../loader/uefi.odin#L14) | Reads up to the input value of `count` into `data` and replaces the count with bytes consumed. A successful zero-byte read signals end of file here. |
| [`File_System`](../../loader/uefi.odin#L16) | Interface obtained from the boot device. Its first callable member opens the volume's root directory. |
| [`File_System.revision`](../../loader/uefi.odin#L17) | Firmware filesystem protocol revision preceding the method pointer. |
| [`File_System.open_volume`](../../loader/uefi.odin#L18) | Takes the filesystem interface and a pointer to a file pointer. On success the returned handle names the root directory. |

### Firmware tables

```odin
Boot_Services :: struct {
	header: [24]u8,
	raise_tpl, restore_tpl: rawptr,
	allocate: proc "c" (kind, memory_type: u32, pages: u64, address: ^u64) -> u64,
	free: proc "c" (address, pages: u64) -> u64,
	get_map: proc "c" (size: ^u64, data: rawptr, key, stride: ^u64, version: ^u32) -> u64,
	pool_and_events: [11]rawptr,
	handle_protocol: proc "c" (handle: rawptr, protocol: ^Guid, result: ^rawptr) -> u64,
	before_locate_path: [3]rawptr,
	locate_device_path: proc "c" (protocol: ^Guid, path: ^rawptr, device: ^rawptr) -> u64,
	images: [5]rawptr,
	exit_boot_services: proc "c" (handle: rawptr, key: u64) -> u64,
	misc: [10]rawptr,
	locate_protocol: proc "c" (protocol: ^Guid, registration: rawptr, iface: ^rawptr) -> u64,
	install_multiple, uninstall_multiple: rawptr,
	crc32: proc "c" (data: rawptr, size: u64, result: ^u32) -> u64,
}
System_Table :: struct {
	before_boot: [96]u8,
	boot: ^Boot_Services,
	count: u64,
	tables: [^]Config_Table,
}
#assert(offset_of(Boot_Services, locate_device_path) == 24+20*8)
#assert(offset_of(Boot_Services, exit_boot_services) == 24+26*8)
#assert(offset_of(Boot_Services, locate_protocol) == 24+37*8)
#assert(offset_of(Boot_Services, crc32) == 24+40*8)
```

| Symbol | Meaning |
| --- | --- |
| [`Boot_Services`](../../loader/uefi.odin#L20) | Partial x64 firmware table containing the methods needed before the kernel takes over. Arrays of unused pointers maintain the real byte offsets. Compile-time assertions check the offsets of LocateDevicePath, ExitBootServices, LocateProtocol and CRC32. |
| [`Boot_Services.header`](../../loader/uefi.odin#L21) | The 24-byte table header preceding the first firmware function pointer. |
| [`Boot_Services.raise_tpl`](../../loader/uefi.odin#L22) | Unused priority-management method. Its slot lies before the page allocator. |
| [`Boot_Services.restore_tpl`](../../loader/uefi.odin#L22) | Unused method that would restore the previous priority. Retained for the table layout. |
| [`Boot_Services.allocate`](../../loader/uefi.odin#L23) | Allocates whole pages. Mode 1 treats the address as an upper limit and returns the chosen base. Mode 2 requests an exact base for the kernel. Both paths use memory type 2. |
| [`Boot_Services.free`](../../loader/uefi.odin#L24) | Releases loader pages on a failed attempt so that a boot manager can retry. |
| [`Boot_Services.get_map`](../../loader/uefi.odin#L25) | Writes the current memory map, actual size, key, descriptor stride and version. The key is passed straight to `exit_boot_services`. |
| [`Boot_Services.pool_and_events`](../../loader/uefi.odin#L26) | Eleven unused pointer slots between memory-map retrieval and protocol lookup. They preserve the firmware table's layout. |
| [`Boot_Services.handle_protocol`](../../loader/uefi.odin#L27) | Given a handle and a GUID, writes the matching interface pointer to `result`. `volume` calls it once for the image and once for the device. |
| [`Boot_Services.before_locate_path`](../../loader/uefi.odin#L28) | Three unused methods after HandleProtocol. |
| [`Boot_Services.locate_device_path`](../../loader/uefi.odin#L29) | Find a Block I/O parent and return the unconsumed part of the path. |
| [`Boot_Services.images`](../../loader/uefi.odin#L30) | Five intervening methods before ExitBootServices. |
| [`Boot_Services.exit_boot_services`](../../loader/uefi.odin#L31) | Ends boot services for the current image using a key from the latest memory map. On success the loader jumps to the kernel immediately. |
| [`Boot_Services.misc`](../../loader/uefi.odin#L32) | Ten skipped slots before protocol lookup. |
| [`Boot_Services.locate_protocol`](../../loader/uefi.odin#L33) | Looks up the graphics interface before the final memory map. |
| [`Boot_Services.crc32`](../../loader/uefi.odin#L35) | Computes the 32-bit checksum of exactly `bundle_size` archive bytes. The method returns firmware status separately from the checksum written through `result`. |
| [`System_Table`](../../loader/uefi.odin#L37) | Partial view of the firmware table passed to `efi_main`. Its boot services pointer provides allocation, protocol, checksum and handoff operations. |
| [`System_Table.before_boot`](../../loader/uefi.odin#L38) | The unused 96-byte prefix before the boot services pointer. |
| [`System_Table.boot`](../../loader/uefi.odin#L39) | Boot services table used by the loader until `exit_boot_services` succeeds. |
| [`System_Table.count`](../../loader/uefi.odin#L40) | Number of configuration table entries. |
| [`System_Table.tables`](../../loader/uefi.odin#L41) | Configuration entries searched for [ACPI information](../../loader/acpi.odin). |

## [loader/entry.asm](../../loader/entry.asm)

### Routines called from Odin

- [`putc`](../../loader/entry.asm#L14) · [Walkthrough](loader.md#putc)
- [`enter_kernel`](../../loader/entry.asm#L33) · [Walkthrough](loader.md#enter_kernel)

### [`_fltused`](../../loader/entry.asm#L102)

Supplies a Win64 linker symbol that LLVM can reference when emitting floating-point code. `dd 0` reserves a four-byte value in the data section. Execution reaches the kernel through `enter_kernel`.

```nasm
_fltused: dd 0
```

[Back to the function index](README.md)
