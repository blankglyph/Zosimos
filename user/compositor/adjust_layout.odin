package compositor

import "os:tiling"

// Keep one desired edit. Project it on a presentation opportunity, not
// for each repeated key. The source policy remains intact during preview.
Layout_Adjust :: struct {
	target: Adjust_Target,
	base, settings: u64,
	kind: enum { Master, Pair, Split, Slot },
	axis: tiling.Split_Axis,
	offset: i64,
	preference: Tile_Preference,
	pair: Floating_Pair,
	edit: tiling.Split_Edit,
	index, count: int,
	windows: [tiling.LIMIT]Window_Id,
}

begin_layout_adjust :: proc "contextless" (a: ^Layout_Adjust, t: Adjust_Target, action: Adjust_Action,
                                          ws: ^Mode_Workspace, scene: ^Frame_Scene,
                                          tree: ^tiling.Split_State = nil) -> bool {
	if a.target != {} || !adjust_target_valid(t,ws,scene) || !eligible_tile(ws,t.window) ||
	   action != .Move && action != .Resize || ws.divider != {} { return false }
	next := Layout_Adjust{target=t,base=ws.base,settings=ws.settings,preference=ws.preference}
	if ws.applied == .Floating {
		slot := pair_slot(&ws.pairs,t.window)
		if action != .Resize || slot < 0 { return false }
		p := ws.pairs[slot]
		next.kind, next.pair, next.axis = .Pair,p,p.axis
		next.offset = i64(p.areas[0].width if p.axis == .Right else p.areas[0].height)
	} else {
		if ws.only != 0 || ws.settings != ws.tiled_settings { return false }
		for m in ws.members[:ws.count] {
			if !tile_participant(m) { continue }
			if m.window == t.window { next.index = next.count }
			next.windows[next.count] = m.window
			next.count += 1
		}
		if next.count < 2 { return false }
		if next.preference == {} { next.preference = tiling.defaults() }
		layout := next.preference.layout
		if action == .Move {
			next.kind = .Slot
		} else if layout == tiling.RECURSIVE {
			if tree == nil { return false }
			visible: [tiling.LIMIT]tiling.Window
			for id, i in next.windows[:next.count] { visible[i].id = u64(id) }
			edit, ok := tiling.visible_divider(tree,{windows=visible[:next.count]},u64(t.window))
			if !ok { return false }
			next.kind, next.edit, next.axis = .Split,edit,edit.axis
		} else {
			if layout < tiling.MASTER_LEFT || layout > tiling.MASTER_BOTTOM ||
			   int(next.preference.masters) >= next.count { return false }
			if layout == tiling.MASTER_TOP || layout == tiling.MASTER_BOTTOM { next.axis = .Below }
		}
	}
	a^ = next
	return true
}

step_layout_adjust :: proc "contextless" (a: ^Layout_Adjust, action: Adjust_Action, fine := false) -> bool {
	if a.target == {} { return false }
	d, direction := adjust_delta(action)
	// A change of master share is relative to the master. Arrow motion
	// instead follows the physical divider, including mirrored layouts.
	if a.kind == .Master {
		if action == .Shrink_Master || action == .Grow_Master {
			d, direction = int(a.axis),-1 if action == .Shrink_Master else 1
		} else if a.preference.layout == tiling.MASTER_RIGHT || a.preference.layout == tiling.MASTER_BOTTOM {
			direction = -direction
		}
	}
	if a.kind == .Slot {
		if action == .Previous { direction = -1 }
		if action == .Next { direction = 1 }
		if direction == 0 { return false }
		a.index = (a.index+int(direction)+a.count)%a.count
		return true
	}
	if direction == 0 || d != int(a.axis) { return false }
	delta := direction*(5 if fine else 50)
	switch a.kind {
	case .Master: a.preference.split = u16(clamp(i64(a.preference.split)+delta,1,999))
	case .Split: a.edit.share = u16(clamp(i64(a.edit.share)+delta,1,999))
	case .Pair: a.offset = clamp(a.offset+direction*(1 if fine else 8),1,i64(max(u32)))
	case .Slot: return false
	}
	return true
}

Layout_Feedback :: struct {
	count: int,
	windows: [tiling.LIMIT]Window_Id,
	tiles: [tiling.LIMIT]tiling.Rect,
	draft: tiling.Split_State, // Policy adopts this only after matching presentation.
}

// Preview and release use the same feasibility checks. Escape drops the
// desired edit locally. No peer can delay cancellation or change focus.
project_adjustment :: proc "contextless" (a: ^Layout_Adjust, t: Adjust_Target, ws: ^Mode_Workspace,
                                        scene: ^Frame_Scene, out: ^Layout_Feedback, commit: bool,
                                        tree: ^tiling.Split_State = nil) -> bool {
	out^ = {}
	if t != a.target || !adjust_target_valid(t,ws,scene) || ws.settings != a.settings || ws.base != a.base ||
	   ws.divider != {} || !eligible_tile(ws,t.window) {
		a^ = {}
		return false
	}
	// Work on a copy so even a refused proposal leaves no active divider.
	next := ws^
	if a.kind == .Pair {
		p := a.pair
		slot := pair_slot(&ws.pairs,t.window)
		if slot < 0 || ws.pairs[slot] != p { return false }
		plan, ok := plan_divider(&next,scene,p.ids,p.axis,a.offset,false)
		if !ok { return false }
		out.count = 2
		copy(out.windows[:],plan.pair.ids[:])
		copy(out.tiles[:],plan.pair.areas[:])
		a.offset = i64(out.tiles[0].width if p.axis == .Right else out.tiles[0].height)
	} else {
		if ws.applied != .Tiling || ws.only != 0 { return false }
		edit := a.edit
		if a.kind == .Slot {
			other := a.windows[a.index]
			if other == t.window { return false }
			if a.preference.layout == tiling.RECURSIVE {
				edit = {action=.Swap,target=u64(t.window),window=u64(other)}
			} else if !swap_tiles(&next,t.window,other) { return false }
		}
		if a.kind == .Master && !choose_tiles(&next,a.preference) { return false }
		if edit != {} && (tree == nil || !invalidate_tile_plan(&next)) { return false }
		req, ok := mode_request(&next,scene,{})
		if !ok { return false }
		tiles := out.tiles[:req.count]
		if edit != {} {
			draft := tree^
			if tiling.plan_split(&draft,tile_input(&req),edit,tiles) != .Ok { return false }
			out.draft = draft
		} else if tiling.builtin(tile_input(&req),req.preference,tiles) != .Ok { return false }
		for w, i in req.windows[:req.count] { out.windows[i] = Window_Id(w.id) }
		out.count = req.count
	}
	if commit { ws^ = next; a^ = {} }
	return true
}

// Direct bindings are single-step transactions. Promotion overrides a
// dormant master. Master count applies only to master layouts.
direct_tile_action :: proc "contextless" (t: Adjust_Target, action: Adjust_Action, ws: ^Mode_Workspace,
                                        scene: ^Frame_Scene, out: ^Layout_Feedback,
                                        tree: ^tiling.Split_State = nil) -> bool {
	out^ = {}
	a: Layout_Adjust
	move := action == .Previous || action == .Next || action == .Promote ||
	        action == .More_Masters || action == .Fewer_Masters
	if !begin_layout_adjust(&a,t,.Move if move else .Resize,ws,scene,tree) || a.kind == .Pair { return false }
	if action == .Promote || action == .More_Masters || action == .Fewer_Masters {
		if a.preference.layout < tiling.MASTER_LEFT || a.preference.layout > tiling.MASTER_BOTTOM { return false }
		if action == .Promote {
			// Unlike an ordinary slot swap this may move a hidden master.
			next := ws^
			if !promote_tile(&next,t.window) { return false }
			req, ok := mode_request(&next,scene,{})
			if !ok || tiling.builtin(tile_input(&req),req.preference,out.tiles[:req.count]) != .Ok { return false }
			for w, i in req.windows[:req.count] { out.windows[i] = Window_Id(w.id) }
			out.count, ws^ = req.count,next
			return true
		}
		a.kind = .Master
		a.preference.masters = u16(clamp(int(a.preference.masters)+(1 if action == .More_Masters else -1),1,a.count))
	} else if !step_layout_adjust(&a,action) { return false }
	return project_adjustment(&a,t,ws,scene,out,true,tree)
}

// End interception even if the final request cannot be admitted. A
// delayed release after a focus or layout change cannot edit a new target.
adjust_layout :: proc "contextless" (a: ^Layout_Adjust, t: Adjust_Target, ws: ^Mode_Workspace,
                                    scene: ^Frame_Scene, action: Adjust_Action, out: ^Layout_Feedback,
                                    fine := false, tree: ^tiling.Split_State = nil) -> bool {
	if a.target == {} { return false }
	if action == .Cancel || t != a.target || !adjust_target_valid(t,ws,scene) ||
	   ws.base != a.base || ws.settings != a.settings {
		a^, out^ = {},{}
		return action == .Cancel
	}
	if action == .Commit {
		ok := project_adjustment(a,t,ws,scene,out,true,tree)
		a^ = {}
		return ok
	}
	return step_layout_adjust(a,action,fine)
}
