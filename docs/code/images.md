# Reading executable images and the boot archive

The loader and `init` share both readers. Both work on addresses in the caller's current mappings. The caller keeps the input bytes alive until it has finished copying the selected segments.

## [shared/image/image.odin](../../shared/image/image.odin)

### [`parse`](../../shared/image/image.odin#L53)

Checks whether a file in memory can be loaded as a static x86-64 executable inside `[low, high)`. On success, `result` describes the entry point and up to eight segments. The function only describes the copies. The loader, `bootstrap` or `init.load` performs them.

**[Lines 53–63](../../shared/image/image.odin#L53-L63)** check the file size before dereferencing `base`, validate the header, reset the output and build the load plan one program header at a time.

```odin
parse :: proc "contextless" (base, size, low, high: u64, result: ^abi.Image) -> bool {
	if size < size_of(Header) { return false }
	h := cast(^Header)uintptr(base)
	if !valid_header(h, size) { return false }
	result^ = abi.Image{entry = h.entry}
	ph := cast([^]Program)uintptr(base+h.phoff)
	for i in 0..<int(h.phnum) {
		if !add_program(result, ph[i], base, size, low, high) { return false }
	}
	return valid_entry(result)
}
```

**[Lines 20–26](../../shared/image/image.odin#L20-L26)** validate the ELF header. The seven identification bytes encode the ELF magic, 64-bit class, little-endian order and version 1. The remaining checks require an executable, machine 62, matching record sizes and an aligned program table. Checking `phoff <= size` first makes `size - phoff` safe. Dividing the remainder by the record size gives the maximum number of headers that fit.

```odin
valid_header :: proc "contextless" (h: ^Header, size: u64) -> bool {
	return size >= size_of(Header) && string(h.ident[:7]) == "\x7fELF\x02\x01\x01" &&
	       h.kind == 2 && h.machine == 62 && h.version == 1 &&
	       h.ehsize == size_of(Header) && h.phsize == size_of(Program) &&
	       h.phoff >= size_of(Header) && h.phoff % 8 == 0 && h.phoff <= size &&
	       u64(h.phnum) <= (size-h.phoff)/size_of(Program)
}
```

**[Lines 29–37](../../shared/image/image.odin#L29-L37)** inspect one program header. Types 2 and 3 would need dynamic loading or an interpreter. Only nonempty `PT_LOAD` records become segments. A zero memory size requires a zero file size. The subtraction checks keep both the source bytes and the destination within bounds. Each start must be page aligned, with permissions R, RW or RX.

```odin
add_program :: proc "contextless" (result: ^abi.Image, p: Program, base, size, low, high: u64) -> bool {
	if p.kind == 2 || p.kind == 3 { return false } // Dynamic image or interpreter
	if p.kind != 1 { return true }
	if p.memsz == 0 { return p.filesz == 0 }
	if result.count >= len(result.segments) || p.offset > size || p.filesz > size-p.offset ||
	   p.memsz < p.filesz || p.address < low || p.address >= high || p.memsz > high-p.address ||
	   p.address % abi.PAGE != 0 || (p.flags != abi.R && p.flags != (abi.R|abi.W) && p.flags != (abi.R|abi.X)) {
		return false
	}
```

**[Lines 38–43](../../shared/image/image.odin#L38-L43)** compare half-open memory ranges. A segment may start exactly where another ends. The test uses `memsz` so even a zero-filled tail counts as occupied. `base+p.offset` records where to read the initialized bytes.

```odin
for other in result.segments[:result.count] {
	if p.address < other.address+other.memory_size && other.address < p.address+p.memsz { return false }
}
result.segments[result.count] = {p.address, base+p.offset, p.filesz, p.memsz, u64(p.flags)}
result.count += 1
return true
```

**[Lines 46–51](../../shared/image/image.odin#L46-L51)** require the entry inside the file-backed portion of an executable segment. For a 100-byte file segment with a 4 KiB memory extent, byte 99 can be an entry and byte 100 cannot.

```odin
valid_entry :: proc "contextless" (result: ^abi.Image) -> bool {
	for s in result.segments[:result.count] {
		if s.flags & abi.X != 0 && result.entry >= s.address && result.entry < s.address+s.file_size { return true }
	}
	return false
}
```

**Use the result only on success.** An early rejection can leave the old result or a partially filled one.

### [`find`](../../shared/image/image.odin#L74)

[`valid_key`](../../shared/image/image.odin#L65) confines the flat archive convention to lookup. The key takes 1–99 bytes without a slash or NUL. A matching header must have a NUL terminator immediately after those bytes. The reader rejects prefixed names, unexpected record types and invalid octal sizes. An empty name ends the scan.

```odin
find :: proc "contextless" (base, size: u64, name: []u8) -> (address, length: u64) {
	if !valid_key(name) { return 0, 0 }
	at: u64
	for at+512 <= size {
		h := cast([^]u8)uintptr(base+at)
		if h[0] == 0 { break }
		if h[156] != '0' || h[345] != 0 { return 0, 0 } // No ustar prefix.
		n: u64
		for i in 124..<135 {
			if h[i] < '0' || h[i] > '7' { return 0, 0 }
			n = n*8 + u64(h[i]-'0')
		}
```

The payload must fit in the archive. Continue scanning after a match so duplicate keys fail. Adding 511 and clearing the low nine bits skips tar padding. A 513-byte payload takes 1,024 bytes before the next header. Missing or ambiguous keys return `(0, 0)`.

```odin
		at += 512
		if n > size-at { return 0, 0 }
		match := h[len(name)] == 0
		for c, i in name {
			if !match || h[i] != c { match = false; break }
		}
		if match {
			if address != 0 { return 0, 0 } // Ambiguous key.
			address, length = base+at, n
		}
		at += (n+511) &~ u64(511)
	}
	return address, length
}
```

### ELF64 record layouts

```odin
Header :: struct {
	ident: [16]u8,
	kind, machine: u16,
	version: u32,
	entry, phoff, shoff: u64,
	flags: u32,
	ehsize, phsize, phnum, shsize, shnum, shindex: u16,
}
Program :: struct {
	kind, flags: u32,
	offset, address, physical, filesz, memsz, alignment: u64,
}
```

| Symbol | Meaning |
| --- | --- |
| [`Header`](../../shared/image/image.odin#L5) | Typed view of the leading 64 bytes of an ELF64 file. `parse` checks file identity, record sizes and program table bounds before using the table. The loader only needs program headers to map the image. |
| [`Header.ident`](../../shared/image/image.odin#L6) | Identification bytes. The reader checks the magic and the bytes for 64-bit, little-endian, version 1 format. |
| [`Header.kind`](../../shared/image/image.odin#L7) | ELF file type. This loader requires 2, an executable image. |
| [`Header.machine`](../../shared/image/image.odin#L7) | Target architecture identifier. The accepted value 62 is x86-64. |
| [`Header.version`](../../shared/image/image.odin#L8) | ELF header version. Must be 1 in addition to the identification byte check. |
| [`Header.entry`](../../shared/image/image.odin#L9) | Virtual address of the first instruction. Must fall inside the file-backed bytes of an executable load segment. |
| [`Header.phoff`](../../shared/image/image.odin#L9) | Byte offset from the file base to the program header table. The parser checks eight-byte alignment and bounds before adding it to `base`. |
| [`Header.shoff`](../../shared/image/image.odin#L9) | Section header table offset. Present in the file layout but unused when mapping load segments. |
| [`Header.flags`](../../shared/image/image.odin#L10) | Architecture-specific ELF header flags. Per-segment permissions come from `Program.flags`. |
| [`Header.ehsize`](../../shared/image/image.odin#L11) | File's declared ELF header length. Must match `size_of(Header)` before the typed view is trusted. |
| [`Header.phsize`](../../shared/image/image.odin#L11) | Size of each program header. Must equal `size_of(Program)` so indexed reads use the correct stride. |
| [`Header.phnum`](../../shared/image/image.odin#L11) | Number of program headers to inspect. The reader checks that this many records fit after `phoff`. |
| [`Header.shsize`](../../shared/image/image.odin#L11) | Byte length of one section header. The loader does not walk this table. |
| [`Header.shnum`](../../shared/image/image.odin#L11) | Number of section headers. The load loop instead uses `phnum`. |
| [`Header.shindex`](../../shared/image/image.odin#L11) | Section index for the section-name strings. No names are required for the segment-based load. |
| [`Program`](../../shared/image/image.odin#L13) | One 56-byte ELF64 program header. A nonempty `PT_LOAD` entry describes a source file span, a destination memory span and the permissions for that region. |
| [`Program.kind`](../../shared/image/image.odin#L14) | Program header type. The parser loads type 1, rejects types 2 and 3 and skips other types. |
| [`Program.flags`](../../shared/image/image.odin#L14) | ELF R, W and X bits. Only R, RW and RX are allowed. The same bits travel with the page copy request. |
| [`Program.offset`](../../shared/image/image.odin#L15) | File-relative start of initialized bytes. Bounds are checked before it becomes a pointer in `Segment.source`. |
| [`Program.address`](../../shared/image/image.odin#L15) | Destination virtual address. Starts on a page boundary inside the caller's permitted range. |
| [`Program.physical`](../../shared/image/image.odin#L15) | ELF physical address field. This project uses the virtual address for placement and allocates user frames separately. |
| [`Program.filesz`](../../shared/image/image.odin#L15) | Initialized byte count. Must fit the file and memory span. Entry validation stops at the end of these bytes. |
| [`Program.memsz`](../../shared/image/image.odin#L15) | Full memory extent. The tail beyond `filesz` starts zeroed. Used to check address bounds and detect overlap. |
| [`Program.alignment`](../../shared/image/image.odin#L15) | File-declared segment alignment. This reader enforces its own page-aligned start rule directly on `address`. |

## [shared/image/image_test.odin](../../shared/image/image_test.odin)

### [`elf_requires_safe_load_regions`](../../shared/image/image_test.odin#L13)

Exercises the ELF reader on the host using a small struct as the entire input file. It first confirms that one readable, executable segment is accepted, then varies one property at a time.

**[Lines 14–23](../../shared/image/image_test.odin#L14-L23)** put a program table immediately after the header and describe a single executable region.

```odin
file: Fixture
file.header = Header{
	kind=2, machine=62, version=1, entry=abi.USER_BASE,
	phoff=size_of(Header), ehsize=size_of(Header), phsize=size_of(Program), phnum=1,
}
copy(file.header.ident[:], transmute([]u8)string("\x7fELF\x02\x01\x01"))
file.ph[0] = Program{
	kind=1, flags=abi.R|abi.X, address=abi.USER_BASE,
	filesz=size_of(file), memsz=abi.PAGE, alignment=abi.PAGE,
}
```

**[Lines 24–31](../../shared/image/image_test.odin#L24-L31)** check the basic cases. The test passes `&file` as an integer address and also checks that 12 bytes cannot hold a header.

```odin
result: abi.Image
base := u64(uintptr(&file))
valid := proc(data: u64, out: ^abi.Image) -> bool {
	return parse(data, size_of(Fixture), abi.USER_BASE, abi.IMAGE_LIMIT, out)
}
testing.expect(t, valid(base, &result))
testing.expect_value(t, result.count, u64(1))
testing.expect(t, !parse(base, 12, abi.USER_BASE, abi.IMAGE_LIMIT, &result))
```

**[Lines 33–42](../../shared/image/image_test.odin#L33-L42)** clone the segment, move it forward one page, then add write permission. The three expected outcomes are rejection for overlap, success for adjacent pages and rejection for writable code.

```odin
file.header.phnum = 2
file.ph[1] = file.ph[0]
testing.expect(t, !valid(base, &result)) // overlapping pages
file.ph[1].address += abi.PAGE
testing.expect(t, valid(base, &result))
file.ph[1].memsz = 0
testing.expect(t, !valid(base, &result)) // nonempty file region with no memory
file.ph[1].memsz = abi.PAGE
file.ph[1].flags |= abi.W
testing.expect(t, !valid(base, &result)) // writable executable
```

**[Lines 43–54](../../shared/image/image_test.odin#L43-L54)** move the entry into the zero-filled tail and try extremely large file offsets, memory sizes and table offsets. Resetting earlier fields helps isolate each failure.

```odin
file.header.phnum = 1
file.header.entry = abi.USER_BASE+abi.PAGE-1
testing.expect(t, !valid(base, &result)) // entry in BSS
file.header.entry = abi.USER_BASE
file.ph[0].offset = max(u64)
testing.expect(t, !valid(base, &result))
file.ph[0].offset = 0
file.ph[0].memsz = max(u64)
testing.expect(t, !valid(base, &result))
file.ph[0].memsz = abi.PAGE
file.header.phoff = max(u64)-7
testing.expect(t, !valid(base, &result))
```

The `!freestanding` build condition keeps these tests out of the boot images.

### [`elf_requires_safe_load_regions.valid`](../../shared/image/image_test.odin#L26)

Calls `parse` with a fixed file length of `size_of(Fixture)` and the same address limits used for real user programs. Only the file address and result pointer vary. The enclosing test calls `parse` directly for the 12-byte case because that case changes the length.

```odin
valid := proc(data: u64, out: ^abi.Image) -> bool {
	return parse(data, size_of(Fixture), abi.USER_BASE, abi.IMAGE_LIMIT, out)
}
```

### [`tar_checks_names_and_lengths`](../../shared/image/image_test.odin#L58)

**[Lines 59–67](../../shared/image/image_test.odin#L59-L67)** build one 1,024-byte archive in memory. The name is `init` and the size field says three bytes. The test checks that `find` returns `base+512` and length 3, skipping the header.

```odin
archive: [1024]u8
name := transmute([]u8)string("init")
copy(archive[:], name)
copy(archive[124:], transmute([]u8)string("00000000003"))
archive[156] = '0'
base := u64(uintptr(&archive))
address, size := find(base, len(archive), name)
testing.expect_value(t, address, base+512)
testing.expect_value(t, size, u64(3))
```

**[Lines 68–74](../../shared/image/image_test.odin#L68-L74)** then search for the prefix `in`, limit the input to 514 bytes (only two payload bytes) and replace an octal digit with `'9'`. Each case must give a zero length. These checks exercise name termination, truncation and size decoding separately.

```odin
_, prefix_size := find(base, len(archive), name[:2])
testing.expect_value(t, prefix_size, u64(0))
_, short_size := find(base, 514, name)
testing.expect_value(t, short_size, u64(0))
archive[130] = '9'
_, bad_size := find(base, len(archive), name)
testing.expect_value(t, bad_size, u64(0))
```

### Test data

```odin
Fixture :: struct {
	header: Header,
	ph: [2]Program,
}
```

| Symbol | Meaning |
| --- | --- |
| [`Fixture`](../../shared/image/image_test.odin#L7) | Supplies a header followed by two program headers in one contiguous object, so the host test can exercise the pointer-based ELF parser without opening a file. |
| [`Fixture.header`](../../shared/image/image_test.odin#L8) | Mutable ELF header. The test sets `phoff` to the header's size so the table starts at the following field. |
| [`Fixture.ph`](../../shared/image/image_test.odin#L9) | Two available program records. Changing `phnum` lets the test switch between a single segment and a pair to check overlap. |

[Back to the function index](README.md)
