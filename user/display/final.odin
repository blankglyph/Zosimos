package display

import "os:abi"
import "os:protocol"
import "os:render"
import rt "os:native"

// A staging grant conveys no right to switch scanout. Only the current
// PRESENT owner can arm a new image or publish the matching completion.
Final_State :: struct {
	last: protocol.Frame_Id,
	armed, filled: bool,
}

arm_image :: proc "contextless" (state: ^Final_State, id: protocol.Frame_Id) -> bool {
	if !render.valid_frame(id) || id.generation < state.last.generation ||
	   id.generation == state.last.generation &&
	   (id.allocation != state.last.allocation || id.sequence <= state.last.sequence) { return false }
	state^ = {last=id,armed=true}
	return true
}

fill_image :: proc "contextless" (state: ^Final_State, id: protocol.Frame_Id, s: ^Scanout,
                                 src: []protocol.RGB) -> bool {
	d := s.layout
	if !state.armed || state.filled || state.last != id || !valid_layout(d,len(s.pixels)) ||
	   u64(d.width)*u64(d.height) != u64(len(src)) { return false }
	for y in 0..<d.height {
		for &out,x in s.pixels[y*d.stride:][:d.width] {
			out = pixel(d.format,src[y*d.width+u32(x)])
		}
	}
	state.filled = true
	return true
}

when abi.OFFLINE_KIT {
	final_image: Final_State

	accept_pixels :: proc "contextless" (s: ^Scanout, m: ^abi.Message) -> int {
		id: protocol.Frame_Id
		if m.length != size_of(id) { return abi.INVALID }
		copy((cast(^[size_of(id)]u8)&id)[:],m.bytes[:m.length])
		if !final_image.armed || final_image.last != id || final_image.filled { return abi.DENIED }
		addr := rt.invoke(abi.BUFFER_READ,protocol.FINAL_PAGES)
		if addr <= 0 { return abi.DENIED }
		n := u64(s.layout.width)*u64(s.layout.height)
		if n > protocol.FINAL_PIXELS { return abi.INVALID }
		src := (cast(^[protocol.FINAL_PIXELS]protocol.RGB)uintptr(addr))[:n]
		return 0 if fill_image(&final_image,id,s,src) else abi.INVALID
	}

	final_control :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, m: ^abi.Message) -> int {
		command: protocol.Final_Image
		copy((cast(^[size_of(command)]u8)&command)[:],m.bytes[:m.length])
		if command.action == .Arm {
			if pair.changed != {} || command.cursor != {} { return abi.BUSY }
			return 0 if arm_image(&final_image,command.id) else abi.DENIED
		}
		if command.action != .Switch || !final_image.armed || !final_image.filled ||
		   command.id != final_image.last { return abi.DENIED }
		candidate := pair^
		if !stage(&candidate,s,{0,0,s.layout.width,s.layout.height}) ||
		   !stage_cursor(&candidate,s,command.cursor) { return abi.INVALID }
		pair^ = candidate
		final_image.armed, final_image.filled = false,false
		if !publish(pair,s) { rt.exit(1) }
		return 0
	}
}
