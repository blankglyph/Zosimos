package compositor

import "os:render"

// The controller supplies the bound lifetime. Layout providers receive
// tile_input only, including the returning window in its logical order.
Tile_Change :: struct {
	kind: enum { None, Minimize, Restore, Float },
	key: Window_Key,
}

@(private)
hidden_tile :: proc "contextless" (ws: ^Mode_Workspace, w: ^Window_Lifetime) -> int {
	if ws.applied != .Tiling || w.key.scene != ws.scene || w.key.owner == 0 ||
	   w.key.window == 0 || w.phase != .Hidden { return -1 }
	for m, i in ws.members[:ws.count] {
		if m.window == w.key.window && m.suspended_owner == w.key.owner &&
		   m.role == .Ordinary && !m.floating_exception && m.minimized { return i }
	}
	return -1
}

@(private)
proposed_member :: proc "contextless" (member: Mode_Member, change: Tile_Change) -> Mode_Member {
	m := member
	if change.kind != .None && m.window == change.key.window {
		m.minimized = change.kind == .Minimize
		m.suspended_owner = change.key.owner if m.minimized else 0
		m.floating_exception = change.kind == .Float
		m.maximized = false
	}
	return m
}

// Insert below auxiliary windows, with no source or mapping to reuse.
// The caller must supply a complete binding before committing this scene.
@(private)
insert_tile_view :: proc "contextless" (scene: ^Frame_Scene, ws: ^Mode_Workspace, id: Window_Id) -> bool {
	layout := &scene.layout
	if layout.count >= len(layout.windows) { return false }
	at := layout.count
	for p, i in layout.windows[:layout.count] {
		if p.key == u64(id) { return false }
		if at == layout.count && !eligible_tile(ws,Window_Id(p.key)) { at = i }
	}
	for j := layout.count; j > at; j -= 1 {
		layout.windows[j], scene.views[j] = layout.windows[j-1], scene.views[j-1]
	}
	layout.windows[at], scene.views[at] = {key=u64(id),workspace=ws.id},{}
	layout.count += 1
	return true
}

@(private)
remove_tile_view :: proc "contextless" (scene: ^Frame_Scene, id: Window_Id) -> bool {
	layout := &scene.layout
	for p, i in layout.windows[:layout.count] {
		if p.key != u64(id) || p.workspace != scene.workspace { continue }
		layout.count -= 1
		for j in i..<layout.count {
			layout.windows[j], scene.views[j] = layout.windows[j+1], scene.views[j+1]
		}
		layout.windows[layout.count], scene.views[layout.count] = {},{}
		return true
	}
	return false
}

// Withdrawal never depends on sibling resize replies. Reflow follows
// confirmation. A deliberate floating fallback also leaves peers alone.
@(private)
stage_tile_visibility :: proc "contextless" (ws: ^Mode_Workspace, scene: ^Frame_Scene, w: ^Window_Lifetime,
                                            ticket: render.Output_Ticket, bindings: ^Window_Bindings,
                                            floating: Frame_Binding) -> bool {
	id := w.key.window
	if ws.visibility != .Visible || ws.applied != .Tiling || ws.ticket != {} ||
	   ws.id == 0 || ws.id != scene.workspace || ws.scene != scene.layout.generation ||
	   w.key.scene != ws.scene || ws.base == 0 || ws.base != scene.layout.revision ||
	   ws.base == max(u64) || ticket.generation == 0 || ticket.generation != ws.output ||
	   ticket.sequence <= ws.last || !render.valid_frame(ticket.frame) { return false }
	next := scene^
	change := Tile_Change{.Minimize,w.key}
	if bindings != nil {
		if ws.settings == 0 || !eligible_tile(ws,id) || !remove_tile_view(&next,id) { return false }
	} else {
		i := hidden_tile(ws,w)
		if i < 0 || floating.window != id || !insert_tile_view(&next,ws,id) { return false }
		m := ws.members[i]
		for size, axis in floating.image {
			if size < m.minimum[axis] || m.maximum[axis] != 0 && size > m.maximum[axis] { return false }
		}
		box := Mode_Box{ws.floating[i].origin,floating.image}
		if !place_ready(&next,id,box,[]Frame_Binding{floating},{}) { return false }
		change.kind = .Float
	}
	if !commit_layout(&next.layout,ws.scene,ws.base+1,next.extent,next.layout.windows[:next.layout.count]) {
		return false
	}
	if bindings != nil && !suspend_window(w,bindings) { return false }
	ws.submitted = {workspace=ws.id,scene=ws.scene,base=ws.base,output=ws.output,
	                intent={mode=.Tiling},settings=ws.tiled_settings,change=change}
	ws.candidate, ws.ticket, ws.last, ws.divider = next,ticket,ticket.sequence,{}
	return true
}

minimize_tile :: proc "contextless" (ws: ^Mode_Workspace, scene: ^Frame_Scene, w: ^Window_Lifetime,
                                   bindings: ^Window_Bindings, ticket: render.Output_Ticket) -> bool {
	return bindings != nil && stage_tile_visibility(ws,scene,w,ticket,bindings,{})
}

restore_floating_tile :: proc "contextless" (ws: ^Mode_Workspace, scene: ^Frame_Scene, w: ^Window_Lifetime,
                                            ready: Frame_Binding, ticket: render.Output_Ticket) -> bool {
	return stage_tile_visibility(ws,scene,w,ticket,nil,ready)
}

// Match the exact submitted lifetime. Discarding a restore leaves it
// hidden. Discarding a hide never reinstates old input or capture.
@(private)
finish_tile_change :: proc "contextless" (ws: ^Mode_Workspace, w: ^Window_Lifetime, presented: bool) -> bool {
	change := ws.submitted.change
	if w == nil || w.key != change.key { return false }
	if !presented {
		return change.kind != .Minimize || w.phase == .Retired || restore_window(w,change.key)
	}
	// A closed lifetime may finish leaving the screen. A restore that
	// landed after retirement stays quarantined for scene reconciliation.
	if change.kind == .Minimize && w.phase == .Retired {
		for member, i in ws.members[:ws.count] {
			if member.window != w.key.window { continue }
			ws.count -= 1
			for j in i..<ws.count {
				ws.members[j], ws.floating[j] = ws.members[j+1], ws.floating[j+1]
			}
			ws.members[ws.count], ws.floating[ws.count] = {},{}
			reconcile_pairs(ws,&ws.candidate,ws.members[:ws.count])
			reconcile_single_tile(ws)
			return true
		}
		return false
	}
	if w.phase != .Hidden { return false }
	for &m in ws.members[:ws.count] {
		if m.window != change.key.window { continue }
		if change.kind != .Minimize && !restore_window(w,change.key) { return false }
		m = proposed_member(m,change)
		if change.kind == .Float { reconcile_pairs(ws,&ws.candidate,ws.members[:ws.count]) }
		if change.kind == .Restore && ws.settings == ws.submitted.settings {
			ws.only = ws.submitted.only
		}
		reconcile_single_tile(ws)
		return true
	}
	return false
}
