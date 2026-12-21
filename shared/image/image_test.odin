#+build !freestanding
package image

import "core:testing"
import "os:abi"

Fixture :: struct {
	header: Header,
	ph: [2]Program,
}

@(test)
elf_requires_safe_load_regions :: proc(t: ^testing.T) {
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
	result: abi.Image
	base := u64(uintptr(&file))
	valid := proc(data: u64, out: ^abi.Image) -> bool {
		return parse(data, size_of(Fixture), abi.USER_BASE, abi.IMAGE_LIMIT, out)
	}
	testing.expect(t, valid(base, &result))
	testing.expect_value(t, result.count, u64(1))
	testing.expect(t, !parse(base, 12, abi.USER_BASE, abi.IMAGE_LIMIT, &result))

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
}

@(test)
tar_checks_names_and_lengths :: proc(t: ^testing.T) {
	archive: [1024]u8
	name := transmute([]u8)string("init")
	copy(archive[:], name)
	copy(archive[124:], transmute([]u8)string("00000000003"))
	archive[156] = '0'
	base := u64(uintptr(&archive))
	address, size := find(base, len(archive), name)
	testing.expect_value(t, address, base+512)
	testing.expect_value(t, size, u64(3))
	_, prefix_size := find(base, len(archive), name[:2])
	testing.expect_value(t, prefix_size, u64(0))
	_, short_size := find(base, 514, name)
	testing.expect_value(t, short_size, u64(0))
	archive[130] = '9'
	_, bad_size := find(base, len(archive), name)
	testing.expect_value(t, bad_size, u64(0))
}

@(test)
tar_rejects_ambiguous_keys :: proc(t: ^testing.T) {
	archive: [2048]u8
	base := u64(uintptr(&archive))
	key := transmute([]u8)string("app.0")
	copy(archive[:], key)
	copy(archive[124:], transmute([]u8)string("00000000001"))
	archive[156] = '0'
	_, padded := find(base, len(archive), transmute([]u8)string("app.0\x00"))
	testing.expect_value(t, padded, u64(0))
	archive[345] = 'x'
	_, prefixed := find(base, len(archive), key)
	testing.expect_value(t, prefixed, u64(0))
	archive[345] = 0
	copy(archive[1024:], archive[:512])
	_, duplicate := find(base, len(archive), key)
	testing.expect_value(t, duplicate, u64(0))
}
