package compositor

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"
import term "os:terminal"

GRID_PRESENT_VERSION :: 1
Grid_Caret :: struct #packed { version, column, row: u8 }

// Private test messages. Keep the rectangle codec independent of the frame
// lifecycle. The trailer follows the optional encoded rectangle.
Frame_Command :: struct {
	action: enum u64 { Acquire, Paint, Present, Cancel, Acquire_Focus, Present_Grid },
	sequence: u64,
}

encode_frame :: proc "contextless" (m: ^abi.Message, op: u64, command: Frame_Command,
                                   r: protocol.Rect = {}, colors: []protocol.RGB = nil, focus: u64 = 0, caret: Grid_Caret = {}) -> bool {
	m^ = {}
	if (command.action == .Acquire_Focus) != (focus != 0) { return false }
	if focus != 0 {
		id := transmute([size_of(focus)]u8)focus
		m.length = u64(copy(m.bytes[:], id[:]))
	}
	if command.action == .Present_Grid {
		packet := transmute([size_of(caret)]u8)caret
		m.length = u64(copy(m.bytes[:], packet[:]))
	}
	if command.action == .Paint && !protocol.encode_rect(m, r, colors) { return false }
	bytes := transmute([size_of(command)]u8)command
	if int(m.length)+len(bytes) > len(m.bytes) { return false }
	m.op = op
	copy(m.bytes[m.length:], bytes[:])
	m.length += len(bytes)
	return true
}

SERVICE_TEST :: #config(SERVICE_TEST, false)
when SERVICE_TEST { fault_during_paint, exit_during_paint: bool }

// Paint copies the entire payload before replying. Only a completed
// Present returns a sequence for subsequent display acknowledgement.
receive_frame :: proc "contextless" (output: ^Frame_Output, frame: ^Copy_Frame, front: ^Surface, m: ^abi.Message, grid := false) -> (int, u64) {
	command: Frame_Command
	if m.length < size_of(command) || m.length > len(m.bytes) { return abi.INVALID, 0 }
	m.length -= size_of(command)
	copy((cast(^[size_of(command)]u8)&command)[:], m.bytes[m.length:])
	focus: u64
	if command.action == .Acquire_Focus {
		if m.length != size_of(focus) { return abi.INVALID, 0 }
		copy((cast(^[size_of(focus)]u8)&focus)[:], m.bytes[:size_of(focus)])
		if focus == 0 { return abi.INVALID, 0 }
	} else if command.action == .Acquire && m.length != 0 { return abi.INVALID, 0 }
	defer {
		if command.action != .Acquire && command.action != .Acquire_Focus { m^ = {} }
	}
	switch command.action {
	case .Acquire, .Acquire_Focus:
		sequence, rc := acquire(frame, front, command.sequence, focus)
		if rc != 0 { return rc, 0 }
		bytes := transmute([size_of(sequence)]u8)sequence
		m^ = abi.Message{length=len(bytes)}
		copy(m.bytes[:], bytes[:])
		return 0, 0
	case .Paint:
		m.op = protocol.PRESENT
		r, colors, ok := protocol.decode_rect(m, {front.area.width,front.area.height})
		if ok && write_region(frame, command.sequence, r, colors) {
			when SERVICE_TEST {
				if exit_during_paint { rt.exit(0) }
				if fault_during_paint { intrinsics.trap() }
			}
			return 0, 0
		}
	case .Present_Grid, .Present:
		status := abi.INVALID
		if command.action == .Present_Grid && grid && m.length == size_of(Grid_Caret) {
			caret := Grid_Caret{m.bytes[0], m.bytes[1], m.bytes[2]}
			if caret.version == GRID_PRESENT_VERSION && int(caret.column) < len(term.Grid_Image{}.cells[0]) &&
			   int(caret.row) < len(term.Grid_Image{}.cells) {
				status = present_frame(output, frame, command.sequence, front, true)
				if status == 0 { frame.caret = caret }
			}
		} else if command.action == .Present && !grid && m.length == 0 {
			status = present_frame(output, frame, command.sequence, front)
		}
		if status == 0 { return 0, command.sequence }
		if status == abi.BUSY { return status, 0 }
		// A rejected focus presentation cannot be repaired and retried
		// under the same selection. A stale sequence owns no such write.
		if frame.activation != 0 { cancel_frame(frame, command.sequence) }
	case .Cancel:
		if m.length == 0 && cancel_frame(frame, command.sequence) { return 0, 0 }
	case:
		return abi.INVALID, 0
	}
	return abi.INVALID, 0
}
