package compositor

import "os:protocol"
import term "os:terminal"

// Bounded scene membership, independent of the terminal session table.
// Order includes empty positions so a temporarily unbound frame (for
// example a trusted failure panel) still occludes things underneath it.
CLIENT_INDEX :: protocol.GRID_WINDOWS
FLOATING_LIMIT :: CLIENT_INDEX+1
Window_Owner :: enum u8 { None, Terminal, Application }
Window_Binding :: struct {
	id: Window_Id,
	owner: Window_Owner,
	authority: int, // exact local endpoint obtained from the trusted binder
}
Window_Order :: [FLOATING_LIMIT]u8
Window_Set :: struct {
	records: [FLOATING_LIMIT]Window_Binding,
	order: Window_Order, // front to back
}

initial_stack :: Window_Order{0,1,2}

attach_window :: proc "contextless" (set: ^Window_Set, slot: int, key: Window_Binding) -> bool {
	if slot < 0 || slot >= len(set.records) || key.id == 0 || key.authority <= 0 ||
	   key.owner != .Terminal && key.owner != .Application || set.records[slot] != {} { return false }
	for item in set.records {
		if item.id == key.id || item.authority == key.authority { return false }
	}
	set.records[slot] = key
	return true
}

owns_window :: proc "contextless" (set: ^Window_Set, slot: int, key: Window_Binding) -> bool {
	return key.id != 0 && slot >= 0 && slot < len(set.records) && set.records[slot] == key
}

detach_window :: proc "contextless" (set: ^Window_Set, slot: int, key: Window_Binding) -> bool {
	if !owns_window(set,slot,key) { return false }
	set.records[slot] = {}
	return true
}

raise_window :: proc "contextless" (order: ^Window_Order, slot: int) {
	for i in 0..<len(order) {
		if int(order[i]) == slot {
			for j := i; j > 0; j -= 1 { order[j] = order[j-1] }
			order[0] = u8(slot)
			return
		}
	}
}

top_hit :: proc "contextless" (order: Window_Order, surfaces: []Surface, parked: u8, pixel: Point) -> int {
	for slot in order {
		i := int(slot)
		if i >= len(surfaces) || parked & task_bit(i) != 0 { continue }
		s := &surfaces[i]
		if s.visible && point_in(pixel,s.area) { return i }
	}
	return -1
}

// This projects the current, authenticated records onto the confirmed
// output. A stale visible button cannot select a successor in its slot.
listed_windows :: proc "contextless" (set: ^Window_Set, shown: []Task_Frame, history: Task_History) -> Task_List {
	list: Task_List
	for f,i in shown {
		if i >= len(set.records) || f.id != set.records[i].id { continue }
		list.ids[i] = f.id
	}
	for rank in ([3]u8{history.recent,history.prior,history.oldest}) {
		if rank == 0 || int(rank) > len(list.ids) { continue }
		id := list.ids[rank-1]
		if id == 0 { continue }
		if list.recent == 0 { list.recent = id }
		else if list.prior == 0 { list.prior = id }
	}
	return list
}

valid_list :: proc "contextless" (list: Task_List, allowed: int) -> bool {
	seen_recent,seen_prior := list.recent == 0,list.prior == 0
	for id,i in list.ids {
		if id == 0 { continue }
		if i >= allowed { return false }
		for j in 0..<i { if id == list.ids[j] { return false } }
		seen_recent = seen_recent || list.recent == id
		seen_prior = seen_prior || list.prior == id
	}
	return seen_recent && seen_prior && (list.prior == 0 || list.recent != 0 && list.prior != list.recent)
}

// Keep a stable pair on today's desktop, including the vacant terminal
// button. The third position is enabled only in the three-owner model.
strip_button :: proc "contextless" (extent: protocol.Extent, count, i: int) -> protocol.Rect {
	if count < 1 || count > FLOATING_LIMIT || i < 0 || i >= count || extent[1] < TASK_BAR_HEIGHT { return {} }
	width := u32(count)*(TASK_WIDTH+TASK_GAP)-TASK_GAP
	if width > extent[0] { return {} }
	x := (extent[0]-width)/2+u32(i)*(TASK_WIDTH+TASK_GAP)
	return {x,extent[1]-TASK_BAR_HEIGHT+TASK_INSET,TASK_WIDTH,term.CELL_H}
}

// Validate a complete cut before applying any of it. A vacant slot can
// still be in the z order but cannot own a button or appear in history.
valid_members :: proc "contextless" (frames: []Task_Frame, ids: []Window_Id,
                                    order: Window_Order, parked: u8, h: Task_History) -> bool {
	if len(ids) != len(frames) || len(ids) == 0 || len(ids) > FLOATING_LIMIT { return false }
	stack,history := u8(0),u8(0)
	for slot,i in order {
		if int(slot) >= len(order) || i < len(ids) && int(slot) >= len(ids) { return false }
		bit := task_bit(int(slot))
		if stack & bit != 0 { return false }
		stack |= bit
	}
	gap := false
	for item in ([3]u8{h.recent,h.prior,h.oldest}) {
		if item == 0 { gap = true; continue }
		i := int(item)-1
		if gap || i >= len(ids) || ids[i] == 0 || history & task_bit(i) != 0 { return false }
		history |= task_bit(i)
	}
	for id,i in ids {
		if id != frames[i].id { return false }
		if id == 0 {
			if frames[i] != {} || parked & task_bit(i) != 0 { return false }
		} else {
			if frames[i].area == {} { return false }
			for j in 0..<i { if ids[j] == id { return false } }
		}
	}
	return parked < task_bit(len(ids))
}

Strip_Plan :: struct { guide, hint: protocol.Rect, pixels: int }
strip_plan :: proc "contextless" (extent: protocol.Extent, count: int) -> (Strip_Plan, bool) {
	a,b := strip_button(extent,count,0),strip_button(extent,count,count-1)
	if count < 2 || b == {} || a.y < TASK_INSET+term.CELL_H { return {},false }
	end := b.x+b.width
	if extent[0]-end < TASK_GAP+20*term.CELL_W { return {},false }
	return {
		guide={a.x,a.y-TASK_INSET-term.CELL_H,2*a.width,term.CELL_H},
		hint={end+TASK_GAP,a.y,20*term.CELL_W,term.CELL_H},
		pixels=((count+2)*TASK_WIDTH+20*term.CELL_W)*term.CELL_H,
	},true
}

// All four edges read one shared strip of solid pixels. The displayed
// outline is a proposal only and never an input target.
outline_edges :: proc "contextless" (r: protocol.Rect, extent: protocol.Extent) -> ([4]protocol.Rect,bool) {
	if r.width == 0 || r.height == 0 || max(r.width,r.height) > START_OFFSET-36 ||
	   r.x > extent[0] || r.width > extent[0]-r.x ||
	   r.y > extent[1] || r.height > extent[1]-r.y { return {},false }
	return {{r.x,r.y,r.width,1},{r.x,r.y+r.height-1,r.width,1},
	        {r.x,r.y,1,r.height},{r.x+r.width-1,r.y,1,r.height}},true
}
