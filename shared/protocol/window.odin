package protocol

import "os:abi"

// A v2 package receives one connection to the private launcher. One
// instance, one stream per scene, no device or desktop commands.
WINDOW_LINK :: "os.window.v1"
WINDOW_CONNECT :: 0x5749_0001
WINDOW_STREAM :: 0x5749_0002
WINDOW_DOCUMENT :: 0x5749_0003
WINDOW_FACTORY :: 0x5749_0010
WINDOW_VERSION :: 1

// Private between the trusted desktop and init. The status belongs to
// a boot-unique launch, even when the selector is subsequently replaced.
Instance_Phase :: enum u8 { Vacant, Loading, Prepared, Running, Retiring, Ended }
Instance_Command :: enum u8 { Inspect, Prepare, Commit, Cancel, Attach, Stop }
Instance_Request :: struct #packed {
	version: u8,
	action: Instance_Command,
	id, scene: u64,
	length: u8,
	selector: [255]u8,
}
Instance :: struct #packed {
	version: u8,
	phase: Instance_Phase,
	id, scene: u64,
	requested: u32,
	reason: int,
	digest: [32]u8,
	length: u8,
	selector: [255]u8,
}
#assert(size_of(Instance) <= len(abi.Payload) && size_of(Instance_Request) <= len(abi.Payload))

// Reasons are scoped to the window launcher. Preserve package and
// storage errors independently of resource failures.
NO_SURFACE :: -101
NO_ROUTE :: -102
NO_BUILD :: -103
NO_WORKER :: -104
NO_IMAGE :: -105
NO_WRITER :: -106
NO_INSTANCE :: -107
WINDOW_BUSY :: -108
NO_CHILD :: -109
