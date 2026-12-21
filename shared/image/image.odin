package image

import "os:abi"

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

// Both the mapped boot loader and the sequential package reader apply
// the same checks. Program offsets are relative to the start of the ELF.
valid_header :: proc "contextless" (h: ^Header, size: u64) -> bool {
	return size >= size_of(Header) && string(h.ident[:7]) == "\x7fELF\x02\x01\x01" &&
	       h.kind == 2 && h.machine == 62 && h.version == 1 &&
	       h.ehsize == size_of(Header) && h.phsize == size_of(Program) &&
	       h.phoff >= size_of(Header) && h.phoff % 8 == 0 && h.phoff <= size &&
	       u64(h.phnum) <= (size-h.phoff)/size_of(Program)
}

// Every permitted load region starts on a new page. Reject shared trailing pages.
add_program :: proc "contextless" (result: ^abi.Image, p: Program, base, size, low, high: u64) -> bool {
	if p.kind == 2 || p.kind == 3 { return false } // Dynamic image or interpreter
	if p.kind != 1 { return true }
	if p.memsz == 0 { return p.filesz == 0 }
	if result.count >= len(result.segments) || p.offset > size || p.filesz > size-p.offset ||
	   p.memsz < p.filesz || p.address < low || p.address >= high || p.memsz > high-p.address ||
	   p.address % abi.PAGE != 0 || (p.flags != abi.R && p.flags != (abi.R|abi.W) && p.flags != (abi.R|abi.X)) {
		return false
	}
	for other in result.segments[:result.count] {
		if p.address < other.address+other.memory_size && other.address < p.address+p.memsz { return false }
	}
	result.segments[result.count] = {p.address, base+p.offset, p.filesz, p.memsz, u64(p.flags)}
	result.count += 1
	return true
}

valid_entry :: proc "contextless" (result: ^abi.Image) -> bool {
	for s in result.segments[:result.count] {
		if s.flags & abi.X != 0 && result.entry >= s.address && result.entry < s.address+s.file_size { return true }
	}
	return false
}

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

valid_key :: proc "contextless" (key: []u8) -> bool {
	if len(key) == 0 || len(key) >= 100 { return false }
	for c in key {
		if c == 0 || c == '/' { return false }
	}
	return true
}

// Restricted ustar reader for the flat, regular files produced by tools/bundle.py.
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
