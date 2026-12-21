package native

import "os:abi"
import "os:protocol"

@(private)
picker_call :: proc "contextless" (picker: int, action: protocol.Save_As_Request, lifetime := 0) -> int {
	m := message()
	m^ = abi.Message{op=protocol.SAVE_AS_METHOD, length=2}
	m.bytes[0], m.bytes[1] = protocol.SAVE_AS_VERSION, u8(action)
	if lifetime > 0 { handle_list()[0] = u64(lifetime) }
	return invoke(abi.SYS_CALL, picker, int(lifetime > 0), abi.REPLY_HANDLE)
}

// Return one create-only grant or an error. After a graphical handoff
// even a cancelled selection needs fresh input and line grants. A failure
// before handoff leaves the old pair live. The caller activates with READ.
choose_document :: proc "contextless" (picker: int, input, line: ^int, slot := 1) -> int {
	if picker <= 0 { return abi.DENIED }
	lifetime := mint_endpoint(protocol.SAVE_AS_LIFETIME)
	if lifetime < 0 { return lifetime }
	defer close(lifetime)
	if line^ > 0 {
		if rc := replace_line(line^, nil, 0); rc != 0 { return rc }
	}
	result := picker_call(picker, .Choose if slot == 1 else .Choose_First, lifetime)
	if line^ > 0 && invoke(abi.SYS_ENDPOINT_INFO, input^) == abi.CLOSED {
		close(input^)
		close(line^)
		input^ = picker_call(picker, .Reader)
		line^ = picker_call(picker, .Line)
	}
	return result
}
