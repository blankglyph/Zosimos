// Structural checks shared by the host builder and guest checker.
// Parsing an untrusted package never authorizes a launch or creates a grant.
package application

import "os:abi"
import "os:catalog"
import "os:image"
import "os:protocol"
import "os:sha256"

MAGIC :: "NAPP\x01\x00\x00\x00"
WINDOW_MAGIC :: "NAPP\x02\x00\x00\x00"
OUTPUT :: protocol.OUTPUT_REQUEST

// One little-endian header and exactly one aligned static executable.
// A complete header fits in the first v1 storage read.
Header :: struct {
	magic: [8]u8,
	native_abi, requested: u32,
	app_id: [16]u8,
	executable_size: u64,
	length: u8,
	command: [255]u8,
}
#assert(size_of(Header) == 296)

protected :: catalog.protected

BAD_ABI :: "Incompatible native ABI. Rebuild the app."
BAD_WINDOW :: "Unsupported window request."
WINDOW_VERSION :: "Unsupported window version."

check_manifest :: proc "contextless" (h: ^Header, size: u64, expected := u32(abi.VERSION)) -> string {
	window := string(h.magic[:]) == WINDOW_MAGIC
	if !window && string(h.magic[:]) != MAGIC { return "Unknown package format or version." }
	if h.app_id == {} { return "Missing application UUID." }
	if window {
		// Recognize an otherwise well-formed version for the intake
		// diagnostic only. Admission always compares the full word.
		if !protocol.window_request(h.requested) {
			if h.requested>>16 != 0 && protocol.window_request(0x10000 | (h.requested & 0xffff)) {
				return WINDOW_VERSION
			}
			return BAD_WINDOW
		}
		if !protocol.WINDOW_WRITER { return "Window v1 unavailable. Use a paired kit." }
		if !protocol.window_selector(string(h.command[:h.length])) {
			return "Use 1-32 visible ASCII characters."
		}
	} else {
		if h.requested == protocol.QUALIFIED_OUTPUT && !protocol.QUALIFIED_WRITER { return "App needs a newer Zosimos." }
		if protocol.window_request(h.requested) || !protocol.executable_request(h.requested) {
			return "Only os.output is allowed for this package."
		}
	}
	if !protocol.valid_selector(string(h.command[:h.length])) { return "Invalid command selector." }
	for c in h.command[h.length:] {
		if c != 0 { return "Invalid command padding." }
	}
	if protected(string(h.command[:h.length])) { return "Reserved command. Choose another name." }
	if h.executable_size == 0 || h.executable_size != size-size_of(Header) {
		return "Executable length mismatch."
	}
	if h.native_abi == 0 || h.native_abi != expected { return BAD_ABI }
	return ""
}

// A single forward pass retains the manifest, one program header, the
// bounded load plan and the build hash. No allocation depends on file data.
Scan :: struct {
	expected: u32,
	size: u64,
	hash: sha256.SHA256,
	header: Header,
	elf: image.Header,
	ph: image.Program,
	index: u64,
	layout: abi.Image,
	issue: string,
}

begin :: proc "contextless" (size: u64) -> Scan {
	s := Scan{expected=abi.VERSION, size=size, hash=sha256.start_hash()}
	if size < size_of(Header) { s.issue = "Truncated package header." }
	return s
}

BAD_ELF :: "Invalid native executable. Rebuild the app."

// Copy a record even when a storage packet or disk page splits it.
// Positions are absolute within the package. Ignore gaps before a record.
record :: proc "contextless" (dst: ^$T, start, at: u64, data: []u8) -> bool {
	end := start+size_of(T)
	limit := at+u64(len(data))
	if at >= end || start >= limit { return false }
	first := max(start, at)
	buf := (cast(^[size_of(T)]u8)dst)[:]
	copy(buf[first-start:], data[first-at:])
	return limit >= end
}

consume :: proc "contextless" (s: ^Scan, data: []u8) -> string {
	at := s.hash.bytes
	if len(data) == 0 || u64(len(data)) > s.size-at { return "Executable length mismatch." }
	if record(&s.header, 0, at, data) {
		if issue := check_manifest(&s.header, s.size, s.expected); issue != "" { return issue }
	}
	if record(&s.elf, size_of(Header), at, data) {
		if !image.valid_header(&s.elf, s.header.executable_size) { return BAD_ELF }
		s.layout.entry = s.elf.entry
	}
	if at+u64(len(data)) >= size_of(Header)+size_of(image.Header) {
		for s.index < u64(s.elf.phnum) {
			offset := size_of(Header)+s.elf.phoff+s.index*size_of(image.Program)
			if !record(&s.ph, offset, at, data) { break }
			if !image.add_program(&s.layout, s.ph, 0, s.header.executable_size, abi.USER_BASE, abi.IMAGE_LIMIT) {
				return BAD_ELF
			}
			s.index += 1
		}
	}
	sha256.hash_bytes(&s.hash, data)
	return ""
}

feed :: proc "contextless" (s: ^Scan, data: []u8) -> string {
	if s.issue == "" { s.issue = consume(s, data) }
	return s.issue
}

// The digest identifies all submitted bytes, including areas outside LOAD
// segments. No partial result or address into the IPC buffer escapes.
finish :: proc "contextless" (s: ^Scan) -> (Header, [32]u8, string) {
	if s.issue != "" { return {}, {}, s.issue }
	if s.hash.bytes != s.size { return {}, {}, "Incomplete package. Try again." }
	if s.index != u64(s.elf.phnum) || !image.valid_entry(&s.layout) { return {}, {}, BAD_ELF }
	hash := s.hash
	return s.header, sha256.finish_hash(&hash), ""
}

intake_error :: proc "contextless" (s: ^Scan, buf: ^protocol.ABI_Message) -> string {
	if buf != nil && s.issue == WINDOW_VERSION && protocol.WINDOW_WRITER {
		n := copy(buf[:], transmute([]u8)string("Declares window v"))
		n += protocol.abi_digits(buf[n:], s.header.requested>>16)
		n += copy(buf[n:], transmute([]u8)string(".\r\nChoose a build for window v1."))
		return string(buf[:n])
	}
	if buf != nil && s.issue == BAD_ABI && s.header.native_abi != 0 {
		return protocol.abi_message(buf,s.header.native_abi,false)
	}
	return s.issue
}

parse :: proc "contextless" (bytes: []u8, buf: ^protocol.ABI_Message = nil) -> (Header, abi.Image, string) {
	s := begin(u64(len(bytes)))
	feed(&s, bytes)
	h, _, issue := finish(&s)
	if issue == BAD_ABI || issue == WINDOW_VERSION { return {}, {}, intake_error(&s,buf) }
	if issue != "" { return {}, {}, issue }
	// Only a contiguous caller can turn file offsets into memory addresses.
	for &segment in s.layout.segments[:s.layout.count] {
		segment.source += u64(uintptr(raw_data(bytes)))+size_of(Header)
	}
	return h, s.layout, ""
}
