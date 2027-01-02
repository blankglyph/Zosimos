package display

import "base:intrinsics"
import "os:abi"
import "os:protocol"
import "os:render"
import rt "os:native"

// A staging grant conveys no right to switch scanout. Only the current
// PRESENT owner can arm a new image or publish the matching completion.
Final_State :: struct {
	last, shown: protocol.Frame_Id,
	damage, converted: protocol.Rect,
	armed, filled: bool,
}

arm_image :: proc "contextless" (state: ^Final_State, id: protocol.Frame_Id) -> bool {
	if !render.valid_frame(id) || id.generation < state.last.generation ||
	   id.generation == state.last.generation &&
	   (id.allocation != state.last.allocation || id.sequence <= state.last.sequence) { return false }
	// A superseded worker may have partly overwritten the hidden buffer.
	shown := state.shown
	if state.armed { shown = {} }
	state^ = {last=id,armed=true,shown=shown}
	return true
}

when ODIN_ARCH == .amd64 {
	// fill_image has checked both spans and the CPU feature. A shuffle
	// reads 16 bytes, including four beyond the RGB group it uses. Use
	// the scalar tail below six remaining triples to keep every read inside this row.
	@(enable_target_feature="ssse3")
	pack_bgrx :: proc "contextless" (s: ^Scanout, src: []protocol.RGB, area: protocol.Rect) {
		d := s.layout
		V :: #simd[16]u8
		for y in area.y..<area.y+area.height {
			row := src[y*d.width+area.x:][:area.width]
			dst := s.pixels[y*d.stride+area.x:][:area.width]
			source := raw_data(row)
			screen := raw_data(dst)
			i := 0
			for ; i+6 <= len(row); i += 4 {
				a := intrinsics.unaligned_load(cast(^V)&source[i])
				v := intrinsics.simd_shuffle(a, V{}, 2,1,0,16, 5,4,3,16, 8,7,6,16, 11,10,9,16)
				intrinsics.unaligned_store(cast(^V)&screen[i],v)
			}
			// The same row pointers cover the tail. Both slices have
			// area.width elements and the remaining indices are below it.
			for ; i < len(row); i += 1 { screen[i] = pixel(abi.BGRX,source[i]) }
		}
	}
}

fill_image :: proc "contextless" (state: ^Final_State, id: protocol.Frame_Id, s: ^Scanout,
                                 src: []protocol.RGB, pair: ^Scanout_Pair = nil,
                                 base := protocol.Frame_Id{}, damage := protocol.Rect{}) -> bool {
	d := s.layout
	if !state.armed || state.filled || state.last != id || !valid_layout(d,len(s.pixels)) ||
	   u64(d.width)*u64(d.height) != u64(len(src)) { return false }
	full := protocol.Rect{0,0,d.width,d.height}
	area := full
	if pair != nil {
		if pair.changed != {} || damage.width == 0 || damage.height == 0 ||
		   damage.x >= d.width || damage.y >= d.height ||
		   damage.width > d.width-damage.x || damage.height > d.height-damage.y { return false }
		// Only a confirmed clean base can justify partial conversion. The
		// grant always contains a complete image, even after replacement.
		if base != {} && base == state.shown && base.generation == id.generation &&
		   base.allocation == id.allocation && pair.repair != {} {
			area = damage
		}
		// Repair and remove the old cursor now. Leave the real pair
		// uncommittable until the controller switches this exact job.
		candidate := pair^
		if !stage(&candidate,s,area) { return false }
		state.damage = candidate.changed
	} else {
		state.damage = full
	}
	state.converted = area
	when ODIN_ARCH == .amd64 {
		_, _, features, _ := intrinsics.x86_cpuid(1, 0)
		if d.format == abi.BGRX && features & (1<<9) != 0 {
			pack_bgrx(s, src, area)
			state.filled = true
			return true
		}
	}
	for y in area.y..<area.y+area.height {
		for &out,x in s.pixels[y*d.stride+area.x:][:area.width] {
			out = pixel(d.format,src[y*d.width+area.x+u32(x)])
		}
	}
	state.filled = true
	return true
}

switch_image :: proc "contextless" (state: ^Final_State, pair: ^Scanout_Pair, s: ^Scanout,
                                   command: protocol.Final_Image) -> int {
	if command.action != .Switch || !state.armed || !state.filled ||
	   command.id != state.last || pair.changed != {} { return abi.DENIED }
	candidate := pair^
	candidate.changed, candidate.cursor = state.damage, {}
	if !stage_cursor(&candidate,s,command.cursor) { return abi.INVALID }
	// The whole old sprite was removed during staging. Repaint it even
	// over a changed underlay. With the very same clipped mask, pixels
	// outside the converted area will then match the last front exactly.
	// The other resource still owes its independent previous repair.
	if candidate.cursor == pair.cursor { candidate.changed = state.converted }
	pair^ = candidate
	state.armed, state.filled = false,false
	return 0
}

when abi.OFFLINE_KIT {
	final_image: Final_State

	when #config(GPU_DELAY_TEST, false) || #config(GPU_FLUSH_TEST, false) {
		// The full-frame path has no terminal records. Match the caret
		// and focus pixels checked independently by test_paired_mvp.
		observe_pair :: proc "contextless" (d: abi.Display_Layout, src: []protocol.RGB) {
			if d.width != 1920 || d.height != 1080 { return }
			accent :: protocol.RGB{91,228,197}
			left := src[368*1920+276] == accent
			right := src[368*1920+996] == accent
			when #config(GPU_DELAY_TEST, false) {
				if delayed_edits == 0 && right && src[512*1920+1164] == accent {
					delayed_edits = 1
					delay_output() // the staging read grant is still live
				} else if delayed_edits == 1 && left && src[512*1920+444] == accent {
					delayed_edits, delay_switch = 2, true
				} else if delayed_edits == 2 && !left {
					delayed_edits = 3
				} else if delayed_edits == 3 && left && !delayed_selection {
					delayed_selection, delay_switch = true, true
				}
			}
			when #config(GPU_FLUSH_TEST, false) {
				if !reset_attempted && left && src[540*1920+405] == accent ||
				   reset_attempted && right { lose_flush = true }
			}
		}
	}

	accept_pixels :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, m: ^abi.Message) -> int {
		request: protocol.Staged_Pixels
		if m.length != size_of(request) { return abi.INVALID }
		copy((cast(^[size_of(request)]u8)&request)[:],m.bytes[:m.length])
		id := request.id
		if !final_image.armed || final_image.last != id || final_image.filled { return abi.DENIED }
		addr := rt.invoke(abi.BUFFER_READ,protocol.FINAL_PAGES)
		if addr <= 0 { return abi.DENIED }
		n := u64(s.layout.width)*u64(s.layout.height)
		if n > protocol.FINAL_PIXELS { return abi.INVALID }
		src := (cast(^[protocol.FINAL_PIXELS]protocol.RGB)uintptr(addr))[:n]
		when #config(GPU_DELAY_TEST, false) || #config(GPU_FLUSH_TEST, false) {
			observe_pair(s.layout,src)
		}
		return 0 if fill_image(&final_image,id,s,src,pair,request.base,request.damage) else abi.INVALID
	}

	final_control :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, m: ^abi.Message) -> int {
		command: protocol.Final_Image
		copy((cast(^[size_of(command)]u8)&command)[:],m.bytes[:m.length])
		if command.action == .Arm {
			if pair.changed != {} || command.cursor != {} { return abi.BUSY }
			return 0 if arm_image(&final_image,command.id) else abi.DENIED
		}
		rc := switch_image(&final_image,pair,s,command)
		if rc != 0 { return rc }
		when #config(GPU_DELAY_TEST, false) {
			if delay_switch { delay_output(); delay_switch = false }
		}
		if !publish(pair,s) { rt.exit(1) }
		final_image.shown = command.id
		return 0
	}
}
