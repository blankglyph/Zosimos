package compositor

import "os:protocol"
import "os:render"

// Private controller state for one live window and output binding. A move
// reuses the retained image. Only a size change needs a client proposal.
Geometry_Change :: struct {
	window: Window_Id,
	generation, serial: u64,
	area: protocol.Rect,
	resize: bool,
}

// The controller supplies one increasing opportunity per useful output
// turn. It can defer live reflow under load or for expensive clients.
Geometry_Opportunity :: struct {
	sequence: u64,
	client_ready, live: bool,
}

Window_Geometry :: struct {
	window: Window_Id,
	generation, serial, last_offer, last_output: u64,
	extent: protocol.Extent,
	confirmed, desired, origin: protocol.Rect,
	dragging, final, revoked: bool,
	owner: Adjust_Owner, // The adjustment in progress. Empty for direct previews.
	active: Geometry_Change,
	pending: render.Output_Ticket,
}

// Start only from a confirmed scene. Replacement requires a fresh binding.
// Placement hints alone cannot create a live window or authorize input.
start_geometry :: proc "contextless" (window: Window_Id, generation: u64, extent: protocol.Extent,
                                     area: protocol.Rect) -> (Window_Geometry, bool) {
	if window == 0 || generation == 0 || !fits(area, extent) { return {}, false }
	return {window=window, generation=generation, extent=extent, confirmed=area, desired=area}, true
}

// An older size remains useful while each offered edge is still on the
// way to the preview. Rectangles already passed fits, including far edges.
compatible_geometry :: proc "contextless" (base, offered, preview: protocol.Rect) -> bool {
	between :: proc "contextless" (a, v, b: u32) -> bool {
		return min(a,b) <= v && v <= max(a,b)
	}
	return between(base.x, offered.x, preview.x) && between(base.y, offered.y, preview.y) &&
	       between(base.x+base.width, offered.x+offered.width, preview.x+preview.width) &&
	       between(base.y+base.height, offered.y+offered.height, preview.y+preview.height)
}

// Motion updates the trusted preview, independently of client readiness.
// Reversal past an offer or release elsewhere revokes it permanently.
// An already submitted output can still land and must be reconciled.
preview_geometry :: proc "contextless" (g: ^Window_Geometry, area: protocol.Rect, final: bool) -> bool {
	if g.generation == 0 || !fits(area, g.extent) { return false }
	if !g.dragging { g.origin, g.owner = g.confirmed, {} }
	if g.active != {} && g.pending == {} && area != g.active.area &&
	   (final || g.final || !compatible_geometry(g.confirmed, g.active.area, area)) {
		g.revoked = true
	}
	g.desired, g.final, g.dragging = area, final, !final
	return true
}

next_geometry :: proc "contextless" (g: ^Window_Geometry, turn: Geometry_Opportunity) -> (Geometry_Change, bool) {
	if g.generation == 0 || g.active != {} || g.desired == g.confirmed ||
	   g.serial == max(u64) || turn.sequence <= g.last_offer { return {}, false }
	resize := g.desired.width != g.confirmed.width || g.desired.height != g.confirmed.height
	if resize && (!turn.client_ready || !turn.live && !g.final) { return {}, false }
	g.serial += 1
	g.last_offer = turn.sequence
	g.active = {g.window, g.generation, g.serial, g.desired, resize}
	return g.active, true
}

// Retire only on definitive refusal, the exact discarded reply, or proof
// that the producer has stopped. A timeout alone cannot free this slot.
// The caller accounts for buffer grants separately until their last use.
reject_geometry :: proc "contextless" (g: ^Window_Geometry, change: Geometry_Change) -> bool {
	if change == {} || g.active != change || g.pending != {} { return false }
	if !g.revoked && g.desired == change.area { g.desired = g.confirmed }
	g.active, g.revoked = {}, false
	return true
}

// Bind a complete, validated client image or the retained image to the
// controller's exact output transaction before submitting it. Only the
// controller can supply the ticket. The client never chooses placement.
stage_geometry :: proc "contextless" (g: ^Window_Geometry, change: Geometry_Change,
                                     image: protocol.Extent, ticket: render.Output_Ticket) -> bool {
	if change == {} || g.active != change || g.revoked || g.pending != {} ||
	   image != {change.area.width,change.area.height} || ticket.generation != g.generation ||
	   ticket.sequence <= g.last_output || !render.valid_frame(ticket.frame) { return false }
	g.pending, g.last_output = ticket, ticket.sequence
	return true
}

// Call after a definitive output result. Newer motion while in flight does
// not change what was actually presented. Preserve it for the next turn.
finish_geometry :: proc "contextless" (g: ^Window_Geometry, ticket: render.Output_Ticket, presented: bool) -> bool {
	if g.generation == 0 || ticket == {} || ticket != g.pending { return false }
	g.pending = {}
	if !presented { return reject_geometry(g, g.active) }
	g.confirmed = g.active.area
	g.active = {}
	return true
}

// Escape restores the drag origin through normal admission and output
// confirmation. Even if the last switch lands, its successor restores the
// original bounds. This does not undo edits made during the gesture.
escape_geometry :: proc "contextless" (g: ^Window_Geometry) -> bool {
	if !g.dragging || g.generation == 0 { return false }
	if g.active != {} && g.pending == {} { g.revoked = true }
	g.desired, g.final, g.dragging = g.origin, true, false
	return true
}

// Lost tracking already gave up this adjustment and kept its size. If its
// Escape turns up late, ask for the starting bounds once after all. Any
// other adjustment, binding or finished result since then refuses this.
escape_lapsed :: proc "contextless" (g: ^Window_Geometry, owner: Adjust_Owner) -> bool {
	if owner == {} || g.owner != owner || g.final { return false }
	g.dragging = g.generation != 0
	return escape_geometry(g)
}

// Loss of authority is distinct from Escape. Suspend targeting if the
// outcome is uncertain. Keep the submission and its resources quarantined
// until independent retirement and a fresh confirmed binding.
cancel_geometry :: proc "contextless" (g: ^Window_Geometry) {
	if g.pending != {} { g.generation = 0 }
	g.desired = g.confirmed
	g.final, g.dragging, g.revoked = false, false, g.active != {}
}
