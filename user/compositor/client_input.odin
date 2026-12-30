package compositor

import "os:protocol"

// A submitted buffer can already be writable while the previous frame
// is still visible. Only identify an image after the switch is confirmed.
input_view :: proc "contextless" (presented, shown, received: u64, uncertain: bool) -> u64 {
	if uncertain || shown == 0 || received <= shown { return 0 }
	return presented
}

Client_Hold :: struct {
	generation, mapping: u64,
	origin: Point,
}

cancel_points :: proc "contextless" (d: ^protocol.Window_Input, hold: ^Client_Hold) -> bool {
	if hold.generation == 0 && d.count == 0 { return false }
	hold^ = {}
	d.count,d.points,d.cancelled = 0,{},1
	return true
}

// The private resolver and input owner must agree before a press or
// wheel can be admitted. Only a live press permits crossing an edge.
// The public record contains no desktop coordinates or peer identity.
client_point :: proc "contextless" (d: ^protocol.Window_Input, hold: ^Client_Hold,
                                    sample: Point_Sample, result: Point_Result, admitted, content: bool,
                                    route: Client_Hold, size: protocol.Extent, view: u64, after, mods: u8) -> bool {
	if d.cancelled != 0 { return false }
	change := sample.change
	primary := change.kind == 1 && change.code == protocol.POINTER_LEFT
	wheel := change.kind == 2 && change.code == protocol.POINTER_WHEEL
	move := change.kind != 1 && change.code < 2
	if !primary && !wheel && !move { return false }
	if hold.generation != 0 && (route != hold^ || !admitted && primary && change.value == 0) {
		return cancel_points(d,hold)
	}
	if !admitted || route.generation == 0 || route.mapping == 0 || !protocol.client_size(size) { return false }
	p := protocol.Window_Point{view=view,time_ns=sample.time_ns,after=after,modifiers=mods}
	if wheel || primary && change.value == 1 {
		if !content || view == 0 { return false }
		if wheel { p.kind,p.wheel = .Wheel,i32(change.value) }
		else { p.kind,hold^ = .Down,route }
	} else {
		if hold.generation == 0 { return false }
		if move { p.kind = .Drag }
		else { p.kind,hold^ = .Up,{} }
	}
	local := local_pixel(result.pixel,route.origin)
	for v,i in local {
		at := v-i64(FRAME_EDGE if i == 0 else FRAME_HEADER)
		last := i64(size[i])-1
		if at < 0 { p.outside |= 1<<uint(i*2) }
		if at > last { p.outside |= 2<<uint(i*2) }
		p.position[i] = u16(clamp(at,0,last))
	}
	if p.outside != 0 && (p.kind == .Down || wheel) { return cancel_points(d,hold) }
	// Only merge stationary samples. A client may use an intermediate
	// position to distinguish a tap from a drag, even inside one pixel row.
	if p.kind == .Drag && d.count != 0 {
		last := &d.points[d.count-1]
		if last.kind == .Drag && last.after == after && last.view == view &&
		   last.outside == p.outside && last.modifiers == mods && last.position == p.position { return true }
	}
	if d.count >= len(d.points) { return cancel_points(d,hold) }
	d.points[d.count] = p
	d.count += 1
	return true
}
