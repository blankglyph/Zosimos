package tiling

// Private built-in policy format. Four bytes per prefix node. Refer to
// positions in the supervisor's association table, never old window IDs.
// Deliberately omit drafts and undo history.
RECOVERY_FORMAT :: 1
SPLIT_BYTES :: 4*(2*LIMIT-1)

@(private)
save_splits :: proc "contextless" (s: ^Split_State, slots: []u64, dst: []u8) -> int {
	n := s.current.count
	if n <= 0 || n > len(s.current.nodes) || len(slots) > LIMIT || len(dst) < n*4 { return 0 }
	buf: [SPLIT_BYTES]u8
	for node, i in s.current.nodes[:n] {
		k := 4*i
		if node.id != 0 {
			for id, j in slots {
				if id == node.id { buf[k] = u8(j+1); break }
			}
			if buf[k] == 0 { return 0 }
		} else {
			buf[k+1],buf[k+2],buf[k+3] = u8(node.axis),u8(node.share),u8(node.share>>8)
		}
	}
	copy(dst,buf[:4*n])
	return 4*n
}

// Validate the whole tree before following branches. A zero in the
// trusted remap means a retired association, not a minimized window.
@(private)
load_splits :: proc "contextless" (data: []u8, slots: []u64) -> (Split_State, bool) {
	if len(data) == 0 || len(data) > SPLIT_BYTES || len(data)%4 != 0 || len(slots) > LIMIT { return {},false }
	for id, i in slots {
		if id == 0 { continue }
		for prior in slots[:i] { if id == prior { return {},false } }
	}
	s: Split_State
	s.current.count = len(data)/4
	needed := 1
	seen: [LIMIT]bool
	for &node, i in s.current.nodes[:s.current.count] {
		if needed == 0 { return {},false }
		k := 4*i
		slot, axis := int(data[k]),data[k+1]
		share := u16(data[k+2]) | u16(data[k+3])<<8
		if slot == 0 {
			if axis > 1 || share == 0 || share >= 1000 { return {},false }
			node.axis, node.share = Split_Axis(axis),share
			needed += 1
		} else {
			if slot > len(slots) || seen[slot-1] || axis != 0 || share != 0 { return {},false }
			seen[slot-1], node.id = true,u64(slot)
			needed -= 1
		}
	}
	if needed != 0 { return {},false }
	// Prune in slot space first. A new ID can equal any old slot.
	for id, i in slots { if id == 0 && seen[i] { forget_split(&s,u64(i+1)) } }
	for &node in s.current.nodes[:s.current.count] {
		if node.id != 0 { node.id = slots[node.id-1] }
	}
	return s,true
}

RECOVERY_BYTES :: 7+SPLIT_BYTES

@(private)
valid_preferences :: proc "contextless" (s: Settings) -> bool {
	if s.layout >= MASTER_LEFT && s.layout <= MASTER_BOTTOM {
		return s.split > 0 && s.split < 1000 && s.masters > 0
	}
	return s.layout == GRID_ROWS || s.layout == GRID_COLUMNS || s.layout == MONOCLE || s.layout == RECURSIVE
}

// Only the built-in provider interprets these preferences. Slot order
// is supplied separately even for a workspace with no active tree.
save_policy :: proc "contextless" (s: Settings, tree: ^Split_State, slots: []u64, dst: []u8) -> int {
	if !valid_preferences(s) || len(dst) < 7 || len(slots) > LIMIT { return 0 }
	n := 7
	if s.layout == RECURSIVE {
		if tree == nil { return 0 }
		written := save_splits(tree,slots,dst[7:])
		if written == 0 { return 0 }
		n += written
	}
	dst[0] = u8(s.layout)
	for v, i in ([3]u16{s.split,s.masters,s.gap}) {
		dst[1+2*i], dst[2+2*i] = u8(v),u8(v>>8)
	}
	return n
}

load_policy :: proc "contextless" (data: []u8, slots: []u64) -> (Settings, Split_State, bool) {
	if len(data) < 7 || len(slots) > LIMIT { return {},{},false }
	values: [3]u16
	for &v, i in values { v = u16(data[1+2*i]) | u16(data[2+2*i])<<8 }
	s := Settings{u32(data[0]),values[0],values[1],values[2]}
	if !valid_preferences(s) { return {},{},false }
	if s.layout != RECURSIVE {
		if len(data) != 7 { return {},{},false }
		return s,{},true
	}
	tree, ok := load_splits(data[7:],slots)
	if !ok { return {},{},false }
	return s,tree,true
}
