package compositor

import "os:protocol"
import "os:render"
import "os:tiling"

// One trusted intent per graphical session. A second press reverses the
// requested mode even if a workspace still shows the previous one.
Layout_Mode :: enum { Tiling, Floating }
Mode_Intent :: struct {
	mode: Layout_Mode,
	serial: u64,
}

toggle_mode :: proc "contextless" (intent: ^Mode_Intent) -> bool {
	if intent.serial == max(u64) { return false }
	intent.mode = .Floating if intent.mode == .Tiling else .Tiling
	intent.serial += 1
	return true
}

// Private shortcut fixture. Read the pre-event key state after the input
// service has checked the stream generation. Consume repeats and release
// of an intercepted space even if Super was released first.
mode_shortcut :: proc "contextless" (intent: ^Mode_Intent, held: ^bool, keys: ^Keymap, event: protocol.Key) -> bool {
	if event.code != 57 { return false }
	if held^ {
		if event.value == 0 { held^ = false }
		return true
	}
	k := &keys.held
	if event.value != 1 || k[57] || !(k[125] || k[126]) ||
	   k[29] || k[97] || k[42] || k[54] || k[56] || k[100] { return false }
	held^ = true
	toggle_mode(intent)
	return true
}

// The controller supplies live membership in remembered tiling order.
// Raising a window changes the scene stack independently of this order.
Mode_Member :: struct {
	window: Window_Id,
	role: enum { Ordinary, Dialog, Utility },
	minimized, maximized: bool,
	suspended_owner: u64, // Controller binding retained across membership refreshes.
	floating_exception: bool, // Already placed independently by the controller.
	minimum, maximum: protocol.Extent, // Content size, in output pixels.
}
tile_participant :: proc "contextless" (m: Mode_Member) -> bool {
	return m.role == .Ordinary && !m.minimized && !m.floating_exception
}

Mode_Box :: struct {
	origin: [2]i32,
	image: protocol.Extent,
}
Tile_Preference :: tiling.Settings
Mode_Request :: struct {
	intent: Mode_Intent,
	workspace: u32,
	scene, base, settings, output: u64,
	preference: Tile_Preference,
	only: Window_Id,
	maximizing: bool,
	change: Tile_Change,
	count: int,
	work: protocol.Rect,
	windows: [len(Layout{}.windows)]tiling.Window,
}
Mode_Workspace :: struct {
	id: u32,
	scene, base, settings, tiled_settings: u64,
	work: protocol.Rect,
	metrics: Frame_Metrics,
	applied: Layout_Mode,
	visibility: enum { Hidden, Visible, Fullscreen },
	preference, before_monocle: Tile_Preference,
	only: Window_Id, // Desired single tile. Zero for an ordinary arrangement.
	count: int,
	members: [len(Layout{}.windows)]Mode_Member,
	floating: [len(Layout{}.windows)]Mode_Box,
	// The caller binds an output lifetime before submitting a switch.
	output, last: u64,
	ticket: render.Output_Ticket,
	submitted: Mode_Request,
	candidate: Frame_Scene,
	pairs: Pair_Set,
	divider: Divider_Plan,
	divider_serial, adjust_serial: u64,
}

// A picker can change the next tiling arrangement while floating.
choose_tiles :: proc "contextless" (ws: ^Mode_Workspace, preference: Tile_Preference) -> bool {
	// Only the provider knows which parameters its layout uses.
	if preference.layout == 0 { return false }
	if preference == ws.preference { return true }
	if ws.settings == max(u64) { return false }
	ws.settings += 1
	if preference.layout == tiling.MONOCLE && ws.preference.layout != tiling.MONOCLE {
		ws.before_monocle = ws.preference
		if ws.before_monocle == {} { ws.before_monocle = tiling.defaults() }
	}
	if preference.layout != tiling.MONOCLE { ws.only, ws.before_monocle = 0,{} }
	ws.preference = preference
	reconcile_single_tile(ws)
	return true
}

// Reconcile confirmed membership or a completed floating move. Keep only
// normal floating bounds, including for a window currently minimized or
// maximized. Dropping a lifetime drops its placement. A replacement has
// no claim on the old occupant's geometry.
remember_layout :: proc "contextless" (ws: ^Mode_Workspace, confirmed: ^Frame_Scene, live: []Mode_Member) -> bool {
	layout := &confirmed.layout
	if ws.id == 0 || ws.id != confirmed.workspace || ws.scene == 0 || ws.scene != layout.generation || layout.revision == 0 ||
	   ws.ticket != {} || len(live) > len(ws.members) || layout.revision < ws.base { return false }
	// Membership can arrive in stacking order. Preserve explicit swaps
	// and append newcomers only after all surviving windows.
	members: [len(ws.members)]Mode_Member
	n := 0
	for prior in ws.members[:ws.count] {
		for member in live {
			if prior.window == member.window { members[n] = member; n += 1; break }
		}
	}
	for member in live {
		known := false
		for prior in members[:n] { if prior.window == member.window { known = true; break } }
		if !known { members[n] = member; n += 1 }
	}
	if n != len(live) { return false }
	saved: [len(ws.floating)]Mode_Box
	visible := 0
	for member, i in members[:n] {
		if member.window == 0 { return false }
		for prior, j in ws.members[:ws.count] {
			if prior.window != member.window { continue }
			saved[i] = ws.floating[j]
			if prior.suspended_owner != 0 {
				if !member.minimized || member.suspended_owner != 0 && member.suspended_owner != prior.suspended_owner {
					return false
				}
				members[i].suspended_owner = prior.suspended_owner
			}
			break
		}
		if member.minimized { continue }
		found := false
		for place, j in layout.windows[:layout.count] {
			if place.key != u64(member.window) || place.workspace != ws.id { continue }
			found = true
			v := confirmed.views[j]
			// Preserve the independent placement through paired resizes.
			// A deliberate move, even during suspension, becomes the new
			// floating placement for just the window that moved.
			if member.role == .Ordinary && !member.maximized {
				paired := paired_area(&ws.pairs,member.window)
				if saved[i] == {} || member.floating_exception ||
				   ws.applied == .Floating && paired != tiling.Rect(place.area) {
					saved[i] = {v.origin,v.image}
				}
			}
			break
		}
		if !found { return false }
		visible += 1
	}
	if visible != layout.count { return false }
	// A repaint or a raise alone must not trigger another tiling pass.
	if members != ws.members || ws.work != confirmed.work || ws.metrics != confirmed.metrics {
		if ws.settings == max(u64) { return false }
		ws.settings += 1
	}
	reconcile_pairs(ws,confirmed,members[:n])
	if ws.base != layout.revision || members != ws.members || ws.work != confirmed.work || ws.metrics != confirmed.metrics {
		ws.divider = {}
	}
	ws.base, ws.work, ws.metrics = layout.revision, confirmed.work, confirmed.metrics
	ws.members, ws.count, ws.floating = members, len(live), saved
	reconcile_single_tile(ws)
	return true
}

// Only visible workspaces need geometry. A fullscreen surface keeps its
// presentation until exit. The policy sees only eligible ordinary IDs.
mode_request :: proc "contextless" (ws: ^Mode_Workspace, scene: ^Frame_Scene, intent: Mode_Intent,
                                  restoring: ^Window_Lifetime = nil) -> (Mode_Request, bool) {
	if ws.visibility != .Visible || ws.ticket != {} || ws.id == 0 || ws.id != scene.workspace || ws.scene == 0 ||
	   ws.scene != scene.layout.generation || ws.base == 0 || scene.layout.revision != ws.base ||
	   restoring == nil && ws.applied == intent.mode && (intent.mode == .Floating || ws.settings == ws.tiled_settings) {
		return {}, false
	}
	req := Mode_Request{intent=intent,workspace=ws.id,scene=ws.scene,base=scene.layout.revision,
	                    settings=ws.settings,output=ws.output,preference=ws.preference,work=scene.work}
	if req.preference == {} { req.preference = tiling.defaults() }
	only := ws.only
	if restoring != nil {
		if intent.mode != .Tiling || hidden_tile(ws,restoring) < 0 { return {},false }
		req.change = {.Restore,restoring.key}
		// A deliberate restore selects this tile in monocle and ends a
		// temporary maximize. Keep the confirmed workspace untouched.
		only = restoring.key.window if ws.preference.layout == tiling.MONOCLE else 0
	}
	if intent.mode == .Tiling && only != 0 {
		req.only = only
		req.maximizing = ws.preference.layout != tiling.MONOCLE
		req.preference = {layout=tiling.MONOCLE}
	}
	for member in ws.members[:ws.count] {
		m := proposed_member(member,req.change)
		if !tile_participant(m) || req.only != 0 && m.window != req.only { continue }
		window := tiling.Window{id=u64(m.window)}
		if intent.mode == .Tiling {
			ok: bool
			window, ok = tile_limits(m,scene.metrics)
			if !ok { return {}, false }
		}
		req.windows[req.count] = window
		req.count += 1
	}
	if req.only != 0 && req.count != 1 { return {},false }
	return req, true
}

// Validate bindings identically for a workspace layout and a paired edit.
// The caller only passes a scratch scene and publishes the whole result.
@(private)
place_ready :: proc "contextless" (next: ^Frame_Scene, id: Window_Id, target: Mode_Box,
                                  ready: []Frame_Binding, exact: tiling.Rect, reuse := false) -> bool {
	for &place, slot in next.layout.windows[:next.layout.count] {
		if place.key != u64(id) || place.workspace != next.workspace { continue }
		old := next.views[slot]
		box := target
		if box == {} { box = {old.origin,old.image} }
		// A controller-confirmed source can be reused at the same image
		// size. A changed size always needs a freshly admitted binding.
		binding: Frame_Binding
		if reuse && box.image == old.image {
			binding = {window=id,mapping=old.mapping,image=old.image,source=old.content.source}
		}
		for b in ready { if b.window == id { binding = b; break } }
		if binding.window == 0 || binding.image != box.image ||
		   binding.image != old.image && binding.mapping == old.mapping { return false }
		binding.park, binding.pan = false, {}
		r, v, valid := project_frame(next.work,next.metrics,binding,box.origin)
		if !valid || exact != {} && (tiling.Rect(r) != exact || v.image != {v.content.area.width,v.content.area.height}) {
			return false
		}
		place.area, next.views[slot] = r,v
		return true
	}
	return false
}

// The layout policy supplies positions in the request's tiling order.
// Floating restores the per-lifetime memory. The controller independently
// supplies ready bindings after admission and exact resize replies. Never
// infer a usable image or a new input mapping from a layout proposal.
stage_mode :: proc "contextless" (ws: ^Mode_Workspace, confirmed: ^Frame_Scene, intent: Mode_Intent,
                                 req: ^Mode_Request, tiles: []tiling.Rect, ready: []Frame_Binding,
                                 ticket: render.Output_Ticket, restoring: ^Window_Lifetime = nil) -> bool {
	current, ok := mode_request(ws,confirmed,intent,restoring)
	tiled := intent.mode == .Tiling
	if !ok || current != req^ || ticket.generation == 0 || ticket.generation != ws.output ||
	   ticket.sequence <= ws.last || !render.valid_frame(ticket.frame) ||
	   len(tiles) != (req.count if tiled else 0) || len(ready) > req.count || req.base == max(u64) { return false }
	if tiled && tiling.validate(tile_input(&current),tiles) != .Ok { return false }
	if req.only != 0 {
		expected: [1]tiling.Rect
		if tiling.builtin(tile_input(&current),current.preference,expected[:]) != .Ok ||
		   tiles[0] != expected[0] { return false }
	}
	for b, i in ready {
		found := false
		for w in req.windows[:req.count] { if w.id == u64(b.window) { found = true; break } }
		if !found { return false }
		for prior in ready[:i] { if prior.window == b.window { return false } }
	}
	// Keep the confirmed stacking order and copy auxiliary windows intact.
	// They owe no response just because the ordinary layout changed.
	next := confirmed^
	if restoring != nil && !insert_tile_view(&next,ws,restoring.key.window) { return false }
	for &v in next.views[:next.layout.count] { v.covered = false }
	n := 0
	for member, i in ws.members[:ws.count] {
		m := proposed_member(member,req.change)
		if !tile_participant(m) { continue }
		if req.only != 0 && m.window != req.only {
			if !cover_tile(&next,m.window) { return false }
			continue
		}
		box: Mode_Box
		exact: tiling.Rect
		if tiled {
			exact = tiles[n]
			requested, valid := tile_box(m,next.metrics,exact)
			if !valid { return false }
			box = requested
		} else {
			exact = paired_area(&ws.pairs,m.window)
			restored, linked := floating_target(ws,i)
			if exact != {} && !linked { return false }
			box = restored
		}
		if !place_ready(&next,m.window,box,ready,exact,reuse=true) { return false }
		n += 1
	}
	if !commit_layout(&next.layout,ws.scene,req.base+1,next.extent,next.layout.windows[:next.layout.count]) {
		return false
	}
	ws.divider = {}
	ws.candidate, ws.submitted = next, req^
	ws.ticket, ws.last = ticket, ticket.sequence
	return true
}

// A later toggle supersedes planning, never the facts of presentation.
// A discarded output changes neither the mode nor any remembered bounds.
// An uncertain switch stays quarantined for independent reconciliation.
finish_mode :: proc "contextless" (ws: ^Mode_Workspace, confirmed: ^Frame_Scene,
                                  ticket: render.Output_Ticket, presented: bool, lifetime: ^Window_Lifetime = nil) -> bool {
	if ticket == {} || ticket != ws.ticket || ticket.generation != ws.output { return false }
	if presented {
		if confirmed.workspace != ws.submitted.workspace || confirmed.layout.generation != ws.submitted.scene ||
		   confirmed.layout.revision != ws.submitted.base {
			return false
		}
	}
	if ws.submitted.change != {} && !finish_tile_change(ws,lifetime,presented) { return false }
	if presented {
		confirmed^ = ws.candidate
		ws.base = confirmed.layout.revision
		was_tiled := ws.applied == .Tiling
		ws.applied = ws.submitted.intent.mode
		if ws.divider != {} { ws.pairs[ws.divider.slot] = ws.divider.pair }
		if ws.applied == .Tiling {
			kind := ws.submitted.change.kind
			if kind == .Minimize {
				ws.tiled_settings = 0 // Reflow survivors on the next opportunity.
			} else if kind != .Float {
				ws.tiled_settings = ws.submitted.settings
				for &m in ws.members[:ws.count] {
					if tile_participant(m) { m.maximized = ws.submitted.maximizing && m.window == ws.submitted.only }
				}
			}
		} else if was_tiled {
			if ws.preference.layout != tiling.MONOCLE { ws.only = 0 }
			for &m in ws.members[:ws.count] { if tile_participant(m) { m.maximized = false } }
		}
	}
	ws.candidate, ws.submitted, ws.ticket, ws.divider = {}, {}, {}, {}
	return true
}
