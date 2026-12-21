#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

acknowledged :: proc(output: ^Frame_Output, frame: ^Copy_Frame, sequence: u64, expected: u64 = 0) -> bool {
	selection, ok := acknowledge_display(output, frame, sequence)
	return ok && selection == expected
}

@(test)
focus_request_only_matches_one_explicit_write :: proc(t: ^testing.T) {
	output: Frame_Output
	k := Keyboard{revision=1}
	pixels: [2][4]protocol.RGB
	area := protocol.Rect{10,20,2,2}
	front := Surface{area,pixels[0][:],true}
	frames := [2]Copy_Frame{{pending={area,pixels[1][:],false}}, {}}
	frame := &frames[0]
	id := u64(prepare_selection(&k, frames[:], 1))
	testing.expect(t, id == 2 && k.target == 0 && frame.focus_request == id)
	m: abi.Message
	testing.expect(t, !encode_frame(&m, 12, {.Acquire_Focus,0}))
	testing.expect(t, !encode_frame(&m, 12, {.Acquire,0}, focus=id))
	testing.expect(t, encode_frame(&m, 13, {.Acquire_Focus,0}, focus=id))
	wrong, _ := receive_frame(&output, &frames[1], &front, &m)
	testing.expect(t, wrong == abi.DENIED && frames[1].phase == .Free)

	// An ordinary frame on the requested surface is still unrelated.
	normal, rc := acquire(frame)
	testing.expect(t, rc == 0 && write_region(frame, normal, {0,0,2,2}, []protocol.RGB{{1,2,3}}))
	testing.expect(t, present_frame(&output, frame, normal, &front) == 0 && frame.activation == 0)
	testing.expect(t, acknowledged(&output, frame, normal) && frame.focus_request == id && k.target == 0)
	// Rejected partial acquire retains the one permitted full fallback.
	_, stale := acquire(frame, &front, normal+1, id)
	testing.expect(t, stale == abi.INVALID && frame.focus_request == id)
	testing.expect(t, encode_frame(&m, 12, {.Acquire_Focus,0}, focus=id))
	granted, _ := receive_frame(&output, frame, &front, &m)
	seq := frame.sequence
	testing.expect(t, granted == 0 && frame.activation != 0 && frame.focus_request == 0)
	testing.expect(t, write_region(frame, seq, {0,0,2,2}, []protocol.RGB{{4,5,6}}))
	testing.expect(t, present_frame(&output, frame, seq, &front) == 0 && frame.activation != 0 && k.target == 0)
	testing.expect(t, !acknowledged(&output, frame, normal) && frame.activation != 0)
	testing.expect(t, acknowledged(&output, frame, seq, id) && frame.activation == 0)
	testing.expect(t, !acknowledged(&output, frame, seq, id))
	_, replay := acquire(frame, &front, seq, id)
	testing.expect(t, replay == abi.DENIED && frame.phase == .Free)
}

@(test)
superseded_display_acknowledgement_cannot_select :: proc(t: ^testing.T) {
	output: Frame_Output
	k := Keyboard{revision=1}
	pixels: [2][1]protocol.RGB
	area := protocol.Rect{0,0,1,1}
	front := Surface{area,pixels[0][:],false}
	frames := [2]Copy_Frame{{pending={area,pixels[1][:],false}}, {}}
	f := &frames[0]
	id := u64(prepare_selection(&k, frames[:], 1))
	seq, rc := acquire(f, focus=id)
	testing.expect(t, rc == 0 && write_region(f, seq, area, []protocol.RGB{{1,2,3}}))
	testing.expect(t, present_frame(&output, f, seq, &front) == 0 && f.activation == id)
	next := u64(prepare_selection(&k, frames[:], 2))
	testing.expect(t, next > id && !retire_surface(&front, f))
	testing.expect(t, acknowledged(&output, f, seq) && f.published == seq && k.target == 0)
	testing.expect(t, frames[1].focus_request == next && front.pixels[0] == {1,2,3})
}

@(test)
malformed_focus_present_consumes_only_its_own_selection :: proc(t: ^testing.T) {
	output: Frame_Output
	k := Keyboard{revision=1}
	pixels: [2][1]protocol.RGB
	area := protocol.Rect{0,0,1,1}
	front := Surface{area,pixels[0][:],false}
	frames := [1]Copy_Frame{{pending={area,pixels[1][:],false}}}
	f := &frames[0]
	for step in 0..<3 {
		id := u64(prepare_selection(&k, frames[:], 1))
		seq, rc := acquire(f, focus=id)
		testing.expect(t, rc == 0 && write_region(f, seq, area, []protocol.RGB{{1,2,3}}))
		for n in seq-1..=seq {
			m: abi.Message
			cmd := Frame_Command{.Present,n}
			if step == 1 { cmd.action = .Present_Grid }
			packet := transmute([size_of(cmd)]u8)cmd
			offset := 1 if step == 2 else 0
			m.length = u64(offset+len(packet))
			copy(m.bytes[offset:], packet[:])
			result, published := receive_frame(&output, f, &front, &m, step != 2)
			testing.expect(t, result == abi.INVALID && published == 0 && !front.visible)
			if n != seq { testing.expect(t, f.activation == id) }
		}
		testing.expect(t, f.phase == .Free && f.activation == 0 && present_frame(&output, f, seq, &front) != 0)
	}
}

@(test)
cancelled_or_replaced_focus_never_activates :: proc(t: ^testing.T) {
	output: Frame_Output
	k := Keyboard{revision=1}
	pixels: [2][4]protocol.RGB
	front := Surface{{10,20,2,2},pixels[0][:],true}
	frames := [2]Copy_Frame{{pending={front.area,pixels[1][:],false}}, {}}
	f := &frames[0]
	stale := u64(prepare_selection(&k, frames[:], 1))
	current := u64(prepare_selection(&k, frames[:], 1))
	_, denied := acquire(f, focus=stale)
	testing.expect(t, current > stale && denied == abi.DENIED)
	seq, _ := acquire(f, focus=current)
	testing.expect(t, cancel_frame(f, seq) && f.activation == 0 && f.focus_request == 0)
	for step in 0..<4 {
		id := u64(prepare_selection(&k, frames[:], 1))
		write, rc := acquire(f, focus=id)
		testing.expect(t, rc == 0 && f.activation != 0)
		switch step {
		case 0: // Matching Present with no pixels.
			m: abi.Message
			testing.expect(t, encode_frame(&m, 12, {.Present,write}))
			rc, _ = receive_frame(&output, f, &front, &m)
			testing.expect(t, rc == abi.INVALID)
		case 1: // Rebind just this paint grant.
			cancel_selection(frames[:1])
		case 2: // A layout change invalidates even a surviving slot.
			cancel_selection(frames[:])
		case 3: // Close and reuse the same slot.
			testing.expect(t, retire_surface(&front, f))
		}
		testing.expect(t, f.activation == 0 && present_frame(&output, f, write, &front) != 0)
		_, rc = acquire(f, focus=id)
		testing.expect(t, rc == abi.DENIED && k.target == 0)
	}
	k.revision = u64(max(int))
	testing.expect(t, prepare_selection(&k, frames[:], 1) == abi.INVALID && f.focus_request == 0)
}

@(test)
publish_complete_frames_and_wait_for_release :: proc(t: ^testing.T) {
	output: Frame_Output
	pixels: [2][4]protocol.RGB
	area := protocol.Rect{100,200,2,2}
	front := Surface{area, pixels[0][:], false}
	frame := Copy_Frame{pending={area,pixels[1][:],false}}
	a, b := protocol.RGB{10,20,30}, protocol.RGB{40,50,60}
	first, rc := acquire(&frame)
	testing.expect(t, rc == 0 && first != 0)
	testing.expect(t, present_frame(&output, &frame, first, &front) != 0)
	testing.expect(t, !write_region(&frame, first, {0,0,1,1}, []protocol.RGB{a}))
	testing.expect(t, write_region(&frame, first, {0,0,2,2}, []protocol.RGB{a}))
	testing.expect(t, write_region(&frame, first, {1,0,1,1}, []protocol.RGB{b}))
	testing.expect(t, !front.visible && pixels[0] == {})
	testing.expect(t, present_frame(&output, &frame, first, &front) == 0)
	testing.expect(t, front.visible && pixels[1] == {a,b,a,a})
	_, busy := acquire(&frame)
	testing.expect(t, busy == abi.BUSY)
	testing.expect(t, !write_region(&frame, first, {0,0,2,2}, []protocol.RGB{b}))
	testing.expect(t, !cancel_frame(&frame, first))
	testing.expect(t, acknowledged(&output, &frame, first) && !acknowledged(&output, &frame, first))
	second, next := acquire(&frame)
	testing.expect(t, next == 0 && second > first)
	testing.expect(t, !write_region(&frame, first, {0,0,2,2}, []protocol.RGB{b}))
	testing.expect(t, write_region(&frame, second, {0,0,2,2}, []protocol.RGB{b}))
	testing.expect(t, present_frame(&output, &frame, first, &front) != 0 && front.pixels[0] == a)
	testing.expect(t, present_frame(&output, &frame, second, &front) == 0 && front.pixels[0] == b)
	testing.expect(t, !acknowledged(&output, &frame, first) && frame.phase == .Presenting)
	testing.expect(t, acknowledged(&output, &frame, second))
}

@(test)
cancellation_and_malformed_messages_preserve_front :: proc(t: ^testing.T) {
	output: Frame_Output
	pixels: [2][4]protocol.RGB
	area := protocol.Rect{10,20,2,2}
	front := Surface{area, pixels[0][:], true}
	frame := Copy_Frame{pending={area,pixels[1][:],false}}
	m: abi.Message
	sequence, rc := acquire(&frame)
	testing.expect(t, rc == 0)
	testing.expect(t, encode_frame(&m, 12, {.Paint,sequence}, {0,0,2,2}, []protocol.RGB{{1,2,3}}))
	status, publication := receive_frame(&output, &frame, &front, &m)
	testing.expect(t, status == 0 && publication == 0)
	for length in ([]u64{0, size_of(Frame_Command)-1, size_of(Frame_Command)+1, len(m.bytes)+1}) {
		m = abi.Message{length=length}
		result, published := receive_frame(&output, &frame, &front, &m)
		testing.expect(t, result == abi.INVALID && published == 0)
	}
	testing.expect(t, encode_frame(&m, 12, {.Cancel,sequence}))
	cancelled, published := receive_frame(&output, &frame, &front, &m)
	testing.expect(t, cancelled == 0 && published == 0 && frame.phase == .Free)
	next, _ := acquire(&frame)
	testing.expect(t, present_frame(&output, &frame, next, &front) != 0 && pixels[0] == {})
	testing.expect(t, !cancel_frame(&frame, sequence) && cancel_frame(&frame, next))
	frame.sequence = max(u64)
	_, exhausted := acquire(&frame)
	testing.expect(t, exhausted == abi.INVALID && frame.phase == .Free)
	too_large: [protocol.MAX_PIXELS]protocol.RGB
	testing.expect(t, !encode_frame(&m, 12, {.Paint,1}, {0,0,len(too_large),1}, too_large[:]))
}

@(test)
private_window_images_do_not_alias :: proc(t: ^testing.T) {
	pixels: [16]protocol.RGB
	a, staging_a := window_images(pixels[:], 0, 4)
	b, staging_b := window_images(pixels[:], 1, 4)
	for image, i in ([4][]protocol.RGB{a, staging_a, b, staging_b}) {
		testing.expect_value(t, len(image), 4)
		for &pixel in image { pixel[0] = u8(i+1) }
	}
	for i in ([3]int{-1, 2, max(int)}) {
		x, y := window_images(pixels[:], i, 4)
		testing.expect(t, x == nil && y == nil)
	}
	x, y := window_images(pixels[:15], 1, 4)
	testing.expect(t, x == nil && y == nil)
	for pixel, i in pixels { testing.expect_value(t, pixel[0], u8(1+i/4)) }
	testing.expect_value(t, int(protocol.GRID_PAGES), 666)
}

@(test)
retirement_waits_for_release_and_scrubs_unfinished_work :: proc(t: ^testing.T) {
	output: Frame_Output
	pixels: [2][4]protocol.RGB
	area := protocol.Rect{0,0,2,2}
	front := Surface{area,pixels[0][:],false}
	frame := Copy_Frame{pending={area,pixels[1][:],false}}
	colors := []protocol.RGB{{255,0,255}}
	first, _ := acquire(&frame)
	testing.expect(t, write_region(&frame, first, area, colors) && present_frame(&output, &frame, first, &front) == 0)
	testing.expect(t, !retire_surface(&front, &frame) && front.visible && acknowledged(&output, &frame, first))
	stale, _ := acquire(&frame)
	testing.expect(t, write_region(&frame, stale, area, colors) && pixels[0] != {} && pixels[1] != {})
	testing.expect(t, retire_surface(&front, &frame) && pixels == {} && frame.phase == .Free)
	testing.expect(t, front.pixels == nil && frame.pending.pixels == nil)
	front = Surface{area,pixels[0][:],false}
	frame.pending = Surface{area,pixels[1][:],false}
	fresh, rc := acquire(&frame)
	testing.expect(t, rc == 0 && fresh > stale && !write_region(&frame, stale, area, colors))
	testing.expect(t, !write_region(&frame, fresh, {0,0,1,1}, colors) && present_frame(&output, &frame, fresh, &front) != 0)
	testing.expect(t, write_region(&frame, fresh, area, colors) && present_frame(&output, &frame, fresh, &front) == 0)
}

@(test)
partial_frames_repair_swaps_and_cancelled_writes :: proc(t: ^testing.T) {
	output: Frame_Output
	pixels: [2][12]protocol.RGB
	area := protocol.Rect{10,20,4,3}
	front := Surface{area,pixels[0][:],false}
	frame := Copy_Frame{pending={area,pixels[1][:],false}}
	white := []protocol.RGB{{255,255,255}}
	_, missing := acquire(&frame, &front, 1)
	testing.expect(t, missing == abi.INVALID)
	base, _ := acquire(&frame)
	testing.expect(t, write_region(&frame, base, {0,0,4,3}, white))
	testing.expect(t, present_frame(&output, &frame, base, &front) == 0 && acknowledged(&output, &frame, base))
	for step in 1..=6 {
		m: abi.Message
		testing.expect(t, encode_frame(&m, 12, {.Acquire,base}))
		rc, _ := receive_frame(&output, &frame, &front, &m)
		testing.expect(t, rc == 0 && m.length == 8)
		seq: u64
		copy((cast(^[8]u8)&seq)[:], m.bytes[:8])
		testing.expect(t, seq > base && pixels[0] == pixels[1])
		testing.expect(t, present_frame(&output, &frame, seq, &front) != 0)
		testing.expect(t, !write_region(&frame, base, {0,0,1,1}, white))
		testing.expect(t, !write_region(&frame, seq, {3,2,2,1}, white))
		testing.expect(t, frame.damage.count == 0)
		r := protocol.Rect{u32(step%4),u32(step%3),1,1}
		testing.expect(t, write_region(&frame, seq, r, []protocol.RGB{{u8(step),0,0}}))
		testing.expect(t, front.pixels[r.y*4+r.x] == white[0])
		if step == 3 {
			testing.expect(t, cancel_frame(&frame, seq) && frame.published == base)
			_, stale := acquire(&frame, &front, seq)
			testing.expect(t, stale == abi.INVALID)
			continue
		}
		testing.expect(t, present_frame(&output, &frame, seq, &front) == 0)
		_, busy := acquire(&frame, &front, base)
		testing.expect(t, busy == abi.BUSY && acknowledged(&output, &frame, seq))
		_, stale := acquire(&frame, &front, base)
		testing.expect(t, stale == abi.INVALID)
		base = seq
	}
	// Even a failed full rebuild cannot leak staging into a later patch.
	abandoned, _ := acquire(&frame)
	testing.expect(t, cancel_frame(&frame, abandoned))
	resumed, rc := acquire(&frame, &front, base)
	testing.expect(t, rc == 0 && pixels[0] == pixels[1] && cancel_frame(&frame, resumed))
	testing.expect(t, retire_surface(&front, &frame))
	_, retired := acquire(&frame, &front, base)
	testing.expect(t, retired == abi.INVALID)
}

@(test)
fragmented_damage_falls_back_to_one_full_region :: proc(t: ^testing.T) {
	d: Damage
	area := protocol.Rect{60,70,99,90}
	for i in 0..=len(d.rects) {
		record_damage(&d, area, {u32(i*2),0,1,1})
	}
	testing.expect(t, d.count == 1 && d.rects[0] == {0,0,99,90})
}
