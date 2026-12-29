package protocol

import "os:abi"

// Private routes for the main shell and a single supervised preparation.
// They are never delegated to the application or to a workspace.
PREPARE_APP :: "os.prepare.v1"
PREPARE_INSTALLED :: 0x4c44_0001
LOAD_FIRST :: 0x4c44_0010
LOAD_WINDOW :: LOAD_FIRST+GRID_WINDOWS
LOAD_VERSION :: 4
LOAD_PLAN :: 1
LOAD_DATA :: 2
LOAD_READY :: 3
LOAD_FAILED :: -41
LOAD_CHANGED :: -42
LOAD_OFFLINE :: -43
LOAD_DESKTOP :: -44
LOAD_COMMAND :: -45

// Only the loader interprets file offsets. The factory gets a normalized
// page recipe, then ordered bytes for one page at a time.
Load_Plan :: struct {
	version, action: u8,
	reserved: [2]u8,
	requested: u32,
	volume, seal: u64,
	digest: [32]u8,
	layout: abi.Image,
}
#assert(size_of(Load_Plan) <= len(abi.Payload))
Load_Header :: struct {
	version, action, segment, reserved: u8,
	offset: u32,
}
LOAD_BYTES :: len(abi.Payload)-size_of(Load_Header)
#assert(size_of(Load_Header) == 8)

// Private completion from the supervised loader, never an application
// exit or an untrusted packet. Keep every u32 requirement distinct from
// ordinary negative status codes. Reject malformed tags before negating.
ABI_TAG :: 1<<32
abi_status :: proc "contextless" (required: u32) -> int {
	if required == 0 || required == abi.VERSION { return LOAD_FAILED }
	return -ABI_TAG-int(required)
}

abi_requirement :: proc "contextless" (status: int) -> u32 {
	if status >= -ABI_TAG || status <= -2*ABI_TAG { return 0 }
	n := u32(-status-ABI_TAG)
	return n if n != abi.VERSION else 0
}

ABI_Message :: [64]u8

abi_digits :: proc "contextless" (dst: []u8, number: u32) -> int {
	digits: [10]u8
	at,n := len(digits),number
	for {
		at -= 1
		digits[at] = '0'+u8(n%10)
		n /= 10
		if n == 0 { return copy(dst,digits[at:]) }
	}
}

// Both lines fit the narrow terminal. Only trusted words and numbers.
abi_message :: proc "contextless" (buf: ^ABI_Message, required: u32, verified: bool) -> string {
	label := "Needs ABI " if verified else "Declares ABI "
	n := copy(buf[:],transmute([]u8)label)
	n += abi_digits(buf[n:],required)
	n += copy(buf[n:],transmute([]u8)string(".\r\nChoose a build for ABI "))
	n += abi_digits(buf[n:],abi.VERSION)
	buf[n] = '.'
	return string(buf[:n+1])
}
