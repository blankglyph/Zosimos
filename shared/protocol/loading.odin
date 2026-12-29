package protocol

import "os:abi"

// Private routes for the main shell and a single supervised preparation.
// They are never delegated to the application or to a workspace.
PREPARE_APP :: "os.prepare.v1"
PREPARE_INSTALLED :: 0x4c44_0001
LOAD_FIRST :: 0x4c44_0010
LOAD_VERSION :: 2
LOAD_PLAN :: 1
LOAD_DATA :: 2
LOAD_READY :: 3
LOAD_FAILED :: -41
LOAD_CHANGED :: -42
LOAD_OFFLINE :: -43

// Only the loader interprets file offsets. The factory gets a normalized
// page recipe, then ordered bytes for one page at a time.
Load_Plan :: struct {
	version, action: u8,
	reserved: [6]u8,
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
