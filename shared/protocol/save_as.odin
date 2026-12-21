package protocol

import "os:abi"

// One shell-issued endpoint per interactive job. Choose accepts only
// a lifetime endpoint. The name comes from the shell's own input.
SAVE_AS :: "save-as"
SAVE_AS_METHOD :: 0x53617665
SAVE_AS_LIFETIME :: 0x53617666
SAVE_AS_VERSION :: 2
Save_As_Request :: enum u8 { Choose, Reader, Line, Choose_First }

save_as_request :: proc "contextless" (m: ^abi.Message, offers: int) -> (Save_As_Request, bool) {
	if m.op != SAVE_AS_METHOD || m.length != 2 || m.bytes[0] != SAVE_AS_VERSION ||
	   m.bytes[1] > u8(Save_As_Request.Choose_First) { return .Choose, false }
	action := Save_As_Request(m.bytes[1])
	return action, offers == int(action == .Choose || action == .Choose_First)
}
