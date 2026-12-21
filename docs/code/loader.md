# From firmware to the kernel

Start at `efi_main` for the order of events. The loader has two jobs before it gives up firmware services. It must put the kernel at its linked address and leave enough information for the kernel to build the first user task.

## [loader/main.odin](../../loader/main.odin)

### [`efi_main`](../../loader/main.odin#L30)

Boots the kernel from the same volume as the UEFI application. Success leaves firmware permanently. Failures print a reason and return an error to firmware.

**[Lines 33–44](../../loader/main.odin#L33-L44)** open the volume and reserve 2,048 pages (8 MiB) at `KERNEL_BASE`. The first `2` in `allocate(2, 2, ...)` requests that exact address. The second marks the pages as loader data. Separate buffers hold the raw ELF file, archive, handoff and memory map.

```odin
bs := system.boot
root := volume(bs, handle)
if root == nil { return fail("cannot open boot volume") }
kernel: u64 = abi.KERNEL_BASE
if bs.allocate(2, 2, 2048, &kernel) != 0 { return fail("kernel address unavailable") }
raw := reserve(bs, 4<<20)
bundle := reserve(bs, abi.MAX_BUNDLE)
info := reserve(bs, abi.PAGE)
memory_map := reserve(bs, 128<<10)
if raw == 0 || bundle == 0 || info == 0 || memory_map == 0 { return fail("out of memory") }
b := cast(^abi.Boot)uintptr(info)
b^ = abi.Boot{magic=abi.MAGIC, version=abi.VERSION, bundle=bundle, memory_map=memory_map}
```

**[Lines 45–59](../../loader/main.odin#L45-L59)** check the kernel against its destination range, compare the tar file's CRC32 with the four bytes in `BOOT.CRC`, then find and validate `init` against the user image range. A failed lookup leaves a zero length, which `parse` rejects before reading a header.

```odin
n := read_file(root, "KERNEL.ELF", raw, 4<<20)
if n == 0 { return fail("missing or unreadable kernel") }
if !image.parse(raw, n, kernel, kernel+(8<<20), &b.kernel) { return fail("invalid kernel ELF") }
b.bundle_size = read_file(root, "BOOT.TAR", bundle, abi.MAX_BUNDLE)
crc, expected: u32
if b.bundle_size == 0 ||
   read_file(root, "BOOT.CRC", u64(uintptr(&expected)), 4) != 4 ||
   bs.crc32(rawptr(uintptr(bundle)), b.bundle_size, &crc) != 0 || crc != expected {
	return fail("damaged boot bundle")
}
root.close(root)
init_base, init_size := image.find(bundle, b.bundle_size, transmute([]u8)string("init"))
if !image.parse(init_base, init_size, abi.USER_BASE, abi.IMAGE_LIMIT, &b.init) {
	return fail("invalid init ELF")
}
```

**[Lines 60–66](../../loader/main.odin#L60-L66)** copy only the kernel segments. `file_size` bytes come from disk. Zeroing the rest through `memory_size` gives globals in BSS their initial values. The descriptors for `init` still point into the archive.

```odin
for i in 0..<b.kernel.count {
	s := b.kernel.segments[i]
	dest := cast([^]u8)uintptr(s.address)
	src := cast([^]u8)uintptr(s.source)
	copy(dest[:s.file_size], src[:s.file_size])
	for j in s.file_size..<s.memory_size { dest[j] = 0 }
}
```

The [GOP lookup](../../loader/graphics.odin) copies the first available protocol's active linear mode before the final memory map. See [display discovery](../manual/03-boot.md#36-display-discovery) for accepted layouts and headless behavior.

[Lines 67–79](../../loader/main.odin#L67-L79) take the final memory map. Each attempt resets its capacity before requesting a fresh key. The ACPI reader uses the existing firmware mappings without allocating or calling firmware. A stale key causes a retry, up to three attempts total.

After a successful exit, `enter_kernel` jumps to the ELF entry with `b`, the populated `abi.Boot` record.

### [`reserve`](../../loader/main.odin#L23)

Asks UEFI for a contiguous block below the kernel's 256 MiB identity-map limit. Returns its physical base, or zero on allocation failure.

On **[lines 23–27](../../loader/main.odin#L23-L27)**, `address` starts as the highest permitted byte. Allocation mode `1` lets firmware replace it with a suitable base. Type `2` keeps this loader data out of the kernel's free list. Integer division in `(bytes+4095)/4096` rounds a partial page up. For example, 4,097 bytes require two pages.

```odin
reserve :: proc "contextless" (bs: ^Boot_Services, bytes: u64) -> u64 {
	address: u64 = abi.RAM_LIMIT-1
	if bs.allocate(1, 2, (bytes+4095)/4096, &address) != 0 { return 0 }
	return address
}
```

### [`fail`](../../loader/main.odin#L16)

Prints `loader: `, the supplied reason and a serial line ending. The return value `0x8000_0000_0000_0001` has the x64 UEFI error bit set and code 1. Each `return fail(...)` in `efi_main` both records the specific cause on COM1 and ends that boot attempt.

```odin
fail :: proc "contextless" (reason: string) -> u64 {
	log("loader: ")
	log(reason)
	log("\r\n")
	return 0x8000_0000_0000_0001
}
```

### [`log`](../../loader/main.odin#L13)

Sends the bytes of an early boot message to `putc`. `transmute([]u8)s` views the existing string as bytes without allocating a copy. The caller supplies any `\r\n`. This path can report a failure even if the boot volume never opened.

```odin
log :: proc "contextless" (s: string) {
	for c in transmute([]u8)s { putc(c) }
}
```

### [`putc`](../../loader/main.odin#L9)

Writes one diagnostic byte directly to COM1. In `loader/entry.asm` [lines 4–8](../../loader/entry.asm#L4-L8), the Win64 argument arrives in `CL`. The stub moves it to `AL`, puts port `0x3f8` in `DX` and executes `out dx, al`. This early path assumes a usable UART and does no readiness polling.

```nasm
putc:
    mov al, cl
    mov dx, 0x3f8
    out dx, al
    ret
```

[Assembly implementation](../../loader/entry.asm#L4)

### [`enter_kernel`](../../loader/main.odin#L10)

Transfers control from the Win64 loader to the System V kernel entry. This call never returns.

In `loader/entry.asm` [lines 11–15](../../loader/entry.asm#L11-L15), `cli` masks interrupts and `cld` sets forward string operations. The address of `abi.Boot` arrives in `RDX` and moves to `RDI`, the kernel's first argument register. `jmp rcx` branches to the supplied entry with no return address. The kernel's `_start` installs its own stack before calling Odin.

```nasm
enter_kernel:
    cli
    cld
    mov rdi, rdx
    jmp rcx
```

[Assembly implementation](../../loader/entry.asm#L11)

## [loader/uefi.odin](../../loader/uefi.odin)

### [`volume`](../../loader/uefi.odin#L45)

Finds the root directory of the device that supplied this running loader. Returns a `^File` that `efi_main` later closes, or `nil` at the first failed lookup.

**[Lines 46–51](../../loader/uefi.odin#L46-L51)** request the Loaded Image protocol using the application handle and `loaded_id`. The returned pointer describes this image. Its `device` field identifies the boot device.

```odin
loaded_id := Guid{0x5b1b31a1, 0x9562, 0x11d2, {0x8e,0x3f,0,0xa0,0xc9,0x69,0x72,0x3b}}
fs_id := Guid{0x964e5b22, 0x6459, 0x11d2, {0x8e,0x39,0,0xa0,0xc9,0x69,0x72,0x3b}}
li, fs: rawptr
root: ^File
if bs.handle_protocol(handle, &loaded_id, &li) != 0 { return nil }
device := (cast(^Loaded_Image)li).device
```

**[Lines 52–53](../../loader/uefi.odin#L52-L53)** request the Simple File System protocol from that device with the second GUID. The cast gives the returned pointer a table of callable methods.

```odin
if bs.handle_protocol(device, &fs_id, &fs) != 0 { return nil }
system := cast(^File_System)fs
```

**[Line 54](../../loader/uefi.odin#L54)** passes the filesystem as its own first argument. `&root` lets firmware write back a directory handle, which `read_file` can open names relative to.

```odin
if system.open_volume(system, &root) != 0 { return nil }
```

### [`read_file`](../../loader/uefi.odin#L58)

Reads a complete boot file into the caller's buffer at `address`. Returns its size in bytes. Zero covers open or read failure, an empty file and a file larger than `capacity`.

**[Lines 59–62](../../loader/uefi.odin#L59-L62)** widen the short ASCII filenames used here into a zero-initialized array of 32 UTF-16 code units. The unused slot after the name supplies the terminator. Mode `1` opens for reading.

```odin
path: [32]u16
for c, i in name { path[i] = u16(c) }
f: ^File
if root.open(root, &f, &path[0], 1, 0) != 0 { return 0 }
```

**[Lines 63–64](../../loader/uefi.odin#L63-L64)** use `n` in both directions. It starts as the maximum byte count and comes back as the number read.

```odin
n := capacity
status := f.read(f, &n, rawptr(uintptr(address)))
```

**[Lines 65–70](../../loader/uefi.odin#L65-L70)** ask for one extra byte into a separate variable and close the file. If the buffer filled exactly and the file ended, `remaining` becomes zero. A value of one means the first read left data behind, so the prefix is rejected.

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
	free: rawptr,
	get_map: proc "c" (size: ^u64, data: rawptr, key, stride: ^u64, version: ^u32) -> u64,
	pool_and_events: [11]rawptr,
	handle_protocol: proc "c" (handle: rawptr, protocol: ^Guid, result: ^rawptr) -> u64,
	protocols_and_images: [9]rawptr,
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
#assert(offset_of(Boot_Services, exit_boot_services) == 24+26*8)
#assert(offset_of(Boot_Services, locate_protocol) == 24+37*8)
#assert(offset_of(Boot_Services, crc32) == 24+40*8)
```

| Symbol | Meaning |
| --- | --- |
| [`Boot_Services`](../../loader/uefi.odin#L20) | Partial x64 firmware table containing the methods needed before the kernel takes over. Arrays of unused pointers maintain the real byte offsets. The two compile-time assertions check the positions of exit and CRC32. |
| [`Boot_Services.header`](../../loader/uefi.odin#L21) | The 24-byte table header preceding the first firmware function pointer. |
| [`Boot_Services.raise_tpl`](../../loader/uefi.odin#L22) | Unused priority-management method. Its slot lies before the page allocator. |
| [`Boot_Services.restore_tpl`](../../loader/uefi.odin#L22) | Unused method that would restore the previous priority. Retained for the table layout. |
| [`Boot_Services.allocate`](../../loader/uefi.odin#L23) | Allocates whole pages. Mode 1 treats the address as an upper limit and returns the chosen base. Mode 2 requests an exact base for the kernel. Both paths use memory type 2. |
| [`Boot_Services.free`](../../loader/uefi.odin#L24) | Unused page-release function. This boot path retains loader allocations after the handoff. |
| [`Boot_Services.get_map`](../../loader/uefi.odin#L25) | Writes the current memory map, actual size, key, descriptor stride and version. The key is passed straight to `exit_boot_services`. |
| [`Boot_Services.pool_and_events`](../../loader/uefi.odin#L26) | Eleven unused pointer slots between memory-map retrieval and protocol lookup. They preserve the firmware table's layout. |
| [`Boot_Services.handle_protocol`](../../loader/uefi.odin#L27) | Given a handle and a GUID, writes the matching interface pointer to `result`. `volume` calls it once for the image and once for the device. |
| [`Boot_Services.protocols_and_images`](../../loader/uefi.odin#L28) | Nine intervening methods that place `exit_boot_services` at offset `24 + 26*8`. |
| [`Boot_Services.exit_boot_services`](../../loader/uefi.odin#L29) | Ends boot services for the current image using a key from the latest memory map. On success the loader jumps to the kernel immediately. |
| [`Boot_Services.misc`](../../loader/uefi.odin#L30) | Ten skipped slots before protocol lookup. |
| [`Boot_Services.locate_protocol`](../../loader/uefi.odin#L31) | Looks up the graphics interface before the final memory map. |
| [`Boot_Services.crc32`](../../loader/uefi.odin#L33) | Computes the 32-bit checksum of exactly `bundle_size` archive bytes. The method returns firmware status separately from the checksum written through `result`. |
| [`System_Table`](../../loader/uefi.odin#L35) | Partial view of the firmware table passed to `efi_main`. Its boot services pointer provides allocation, protocol, checksum and handoff operations. |
| [`System_Table.before_boot`](../../loader/uefi.odin#L36) | The first 96 bytes of the x64 table. Kept as a single array because this loader needs only the following pointer. |
| [`System_Table.boot`](../../loader/uefi.odin#L37) | Boot services table used by the loader until `exit_boot_services` succeeds. |

## [loader/entry.asm](../../loader/entry.asm)

### Routines called from Odin

- [`putc`](../../loader/entry.asm#L4) · [Walkthrough](loader.md#putc)
- [`enter_kernel`](../../loader/entry.asm#L11) · [Walkthrough](loader.md#enter_kernel)

### [`_fltused`](../../loader/entry.asm#L20)

Supplies a Win64 linker symbol that LLVM can reference when emitting floating-point code. `dd 0` reserves a four-byte value in the data section. Execution reaches the kernel through `enter_kernel`.

```nasm
_fltused: dd 0
```

[Back to the function index](README.md)
