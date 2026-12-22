package compositor

import "os:protocol"
import "os:render"
import "os:tiling"

// Only an explicit controller action can establish a relationship. Keep it
// separate from stacking, activation, ordinary snapping and tiling order.
Floating_Pair :: struct {
	ids: [2]Window_Id,
	axis: tiling.Split_Axis,
	areas: [2]tiling.Rect,
}

Pair_Set :: [len(Layout{}.windows)/2]Floating_Pair

Divider_Plan :: struct {
	serial, scene, base, settings, output: u64,
	workspace: u32,
	slot: int,
	pair: Floating_Pair,
	boxes: [2]Mode_Box,
}

pair_slot :: proc "contextless" (pairs: ^Pair_Set, id: Window_Id) -> int {
	if id != 0 {
		for p, i in pairs {
			if p.ids[0] == id || p.ids[1] == id { return i }
		}
	}
	return -1
}

@(private)
pair_members :: proc "contextless" (members: []Mode_Member, ids: [2]Window_Id) -> ([2]Mode_Member, bool) {
	result: [2]Mode_Member
	for id, i in ids {
		for m in members {
			if m.window == id && m.role == .Ordinary && !m.floating_exception { result[i] = m; break }
		}
		if result[i].window == 0 { return {},false }
	}
	return result,ids[0] != ids[1]
}

// A surviving sibling keeps its own position. Matching placement alone
// never reattaches a closed lifetime. A suspended member need not be visible.
reconcile_pairs :: proc "contextless" (ws: ^Mode_Workspace, scene: ^Frame_Scene, members: []Mode_Member) {
	if ws.work != scene.work || ws.metrics != scene.metrics { ws.pairs = {}; return }
	for &p in ws.pairs {
		if p == {} { continue }
		live, valid := pair_members(members,p.ids)
		if !valid { p = {}; continue }
		windows: [2]tiling.Window
		for m, i in live {
			w, ok := tile_limits(m,scene.metrics)
			if !ok { valid = false; break }
			windows[i] = w
			if ws.applied != .Floating || m.minimized || m.maximized { continue }
			for place in scene.layout.windows[:scene.layout.count] {
				if place.key == u64(m.window) && tiling.Rect(place.area) != p.areas[i] { valid = false }
			}
		}
		if !valid || tiling.validate({tiling.Rect(scene.work),windows[:],0},p.areas[:]) != .Ok { p = {} }
	}
}

@(private)
paired_area :: proc "contextless" (pairs: ^Pair_Set, id: Window_Id) -> tiling.Rect {
	slot := pair_slot(pairs,id)
	if slot < 0 { return {} }
	p := pairs[slot]
	return p.areas[0 if id == p.ids[0] else 1]
}

// Keep the pre-link normal placement independently. A restore can consult
// this target before presenting a previously hidden or maximized member.
floating_target :: proc "contextless" (ws: ^Mode_Workspace, index: int) -> (Mode_Box, bool) {
	m := ws.members[index]
	area := paired_area(&ws.pairs,m.window)
	if area == {} { return ws.floating[index],false }
	return tile_box(m,ws.metrics,area)
}

// Both drag and keyboard changes supply a pixel offset within the work area.
// A failed or superseded edit must not leave an older offer admissible.
plan_divider :: proc "contextless" (ws: ^Mode_Workspace, scene: ^Frame_Scene, ids: [2]Window_Id,
                                   axis: tiling.Split_Axis, offset: i64, link: bool) -> (Divider_Plan, bool) {
	if ws.ticket != {} { return {},false }
	ws.divider = {}
	if ws.applied != .Floating || ws.visibility != .Visible || ws.id == 0 || ws.id != scene.workspace ||
	   ws.scene == 0 || ws.scene != scene.layout.generation || ws.base == 0 || ws.base != scene.layout.revision ||
	   ws.output == 0 || ws.work != scene.work || ws.metrics != scene.metrics || ws.divider_serial == max(u64) {
		return {},false
	}
	slot := pair_slot(&ws.pairs,ids[0])
	if link {
		if slot >= 0 || pair_slot(&ws.pairs,ids[1]) >= 0 { return {},false }
		for p, i in ws.pairs { if p == {} { slot = i; break } }
		if slot < 0 { return {},false }
	} else if slot < 0 || ws.pairs[slot].ids != ids || ws.pairs[slot].axis != axis { return {},false }
	live, ok := pair_members(ws.members[:ws.count],ids)
	if !ok { return {},false }
	plan := Divider_Plan{scene=ws.scene,base=ws.base,settings=ws.settings,workspace=ws.id,output=ws.output,
	                    slot=slot,pair={ids=ids,axis=axis}}
	windows: [2]tiling.Window
	for m, i in live {
		if m.minimized || m.maximized { return {},false }
		w, valid := tile_limits(m,scene.metrics)
		if !valid { return {},false }
		windows[i] = w
	}
	input := tiling.Input{tiling.Rect(scene.work),windows[:],0}
	if tiling.divide_pair(input,axis,offset,plan.pair.areas[:]) != .Ok { return {},false }
	for m, i in live {
		box, valid := tile_box(m,scene.metrics,plan.pair.areas[i])
		if !valid { return {},false }
		plan.boxes[i] = box
	}
	ws.divider_serial += 1
	plan.serial = ws.divider_serial
	ws.divider = plan
	return plan,true
}

// A thin trusted outline gives immediate feedback without new client
// images. It describes no input authority or application hit region.
divider_mark :: proc "contextless" (p: Floating_Pair, released: bool) -> render.Resize_Mark {
	line := protocol.Rect(p.areas[1])
	if p.axis == .Right { line.width = 1 } else { line.height = 1 }
	return {frame=line,content=line,released=released}
}

cancel_divider :: proc "contextless" (ws: ^Mode_Workspace) -> bool {
	if ws.ticket != {} || ws.divider == {} { return false }
	ws.divider = {}
	return true
}

// Even a queued presentation cannot recreate a link after unlink. Its
// actual geometry must still be reconciled by finish_mode.
unlink_pair :: proc "contextless" (ws: ^Mode_Workspace, window: Window_Id) -> bool {
	if window == 0 { return false }
	slot := pair_slot(&ws.pairs,window)
	p := ws.divider.pair
	in_plan := p.ids[0] == window || p.ids[1] == window
	if in_plan { ws.divider = {} }
	if slot >= 0 { ws.pairs[slot] = {} }
	return slot >= 0 || in_plan
}

stage_divider :: proc "contextless" (ws: ^Mode_Workspace, confirmed: ^Frame_Scene, plan: Divider_Plan,
                                    ready: []Frame_Binding, ticket: render.Output_Ticket) -> bool {
	if plan.serial == 0 || plan != ws.divider || ws.ticket != {} || ws.visibility != .Visible ||
	   ws.applied != .Floating || ws.scene != plan.scene || ws.id != plan.workspace || ws.base != plan.base ||
	   plan.settings != ws.settings || ws.output != plan.output || ws.base == max(u64) ||
	   confirmed.workspace != ws.id || confirmed.layout.generation != ws.scene || confirmed.layout.revision != ws.base ||
	   confirmed.work != ws.work || confirmed.metrics != ws.metrics || len(ready) != 2 ||
	   ticket.generation != ws.output || ticket.sequence <= ws.last || !render.valid_frame(ticket.frame) { return false }
	next := confirmed^
	for id, i in plan.pair.ids {
		if !place_ready(&next,id,plan.boxes[i],ready,plan.pair.areas[i]) { return false }
	}
	if !commit_layout(&next.layout,ws.scene,ws.base+1,next.extent,next.layout.windows[:next.layout.count]) { return false }
	ws.submitted = {workspace=ws.id,scene=ws.scene,base=ws.base,output=ws.output,intent={mode=.Floating}}
	ws.candidate, ws.ticket, ws.last = next,ticket,ticket.sequence
	return true
}
