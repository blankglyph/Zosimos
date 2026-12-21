#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
views_reject_stale_bindings_and_superseded_acknowledgements :: proc(t: ^testing.T) {
	v := View_Control{binding=3, binding_pending=true}
	bind := View_Message{VIEW_VERSION,.Bind,3,0}
	testing.expect(t, !acknowledge(&v, bind))
	v.binding_pending = false
	testing.expect(t, acknowledge(&v, bind) && !acknowledge(&v, bind))
	v.selection, v.due = 10, 100
	old, ok := next_action(&v)
	testing.expect(t, ok && old == {VIEW_VERSION,.Select,3,10})
	v.selection, v.due = 12, 200
	current, ready := next_action(&v)
	testing.expect(t, ready && !acknowledge(&v, old) && v.due == 200)
	v.replace = true
	cmd, pending := next_action(&v)
	testing.expect(t, pending && cmd.action == .Replace)
	testing.expect(t, acknowledge(&v, current) && v.selection == 0 && v.due == 0 && v.replace)
	v = {binding=4, attached=true, selection=12, due=300}
	testing.expect(t, !acknowledge(&v, current) && v.selection == 12 && v.due == 300)
	m: abi.Message
	packet := transmute([size_of(current)]u8)current
	m.length = u64(copy(m.bytes[:], packet[:]))
	decoded, valid := view_message(&m)
	testing.expect(t, valid && decoded == current)
	for i in 0..<3 {
		bad := m
		switch i {
		case 0: bad.length -= 1
		case 1: bad.bytes[0] += 1
		case 2: bad.bytes[1] = u8(View_Action.Bind)
		}
		_, accepted := view_message(&bad)
		testing.expect(t, !accepted)
	}
}

@(test)
renderer_damage_excludes_the_header :: proc(t: ^testing.T) {
	_, visible := grid_content({0,0,660,64})
	testing.expect(t, !visible)
	body, ok := grid_content({10,63,50,5})
	testing.expect(t, ok && body == {10,64,50,4})
	full, all := grid_content({0,0,660,344})
	testing.expect(t, all && full == {0,64,660,280})
}

@(test)
grid_caret_is_validated_before_publication :: proc(t: ^testing.T) {
	output: Frame_Output
	area := protocol.Rect{0,0,2,2}
	pixels: [2][4]protocol.RGB
	s := Surface{area, pixels[0][:], false}
	f := Copy_Frame{pending={area, pixels[1][:], false}}
	seq, _ := acquire(&f)
	m: abi.Message
	for invalid in ([]Grid_Caret{{0,0,0},{1,44,0},{1,0,8},{1,255,255},{1,0,0}}) {
		testing.expect(t, encode_frame(&m, 12, {.Present_Grid,seq}, caret=invalid))
		rc, _ := receive_frame(&output, &f, &s, &m, true)
		testing.expect(t, rc == abi.INVALID && !s.visible && f.caret == {})
	}
	testing.expect(t, write_region(&f, seq, area, []protocol.RGB{{12,34,56}}))
	for step in 0..<2 {
		if step == 1 { seq, _ = acquire(&f, &s, f.published) }
		c := Grid_Caret{1, u8(43-step), 7}
		testing.expect(t, encode_frame(&m, 12, {.Present_Grid,seq}, caret=c))
		rc, published := receive_frame(&output, &f, &s, &m, true)
		testing.expect(t, rc == 0 && published == seq && f.caret == c && acknowledged(&output, &f, seq))
		testing.expect(t, s.pixels[0] == {12,34,56})
	}
}
