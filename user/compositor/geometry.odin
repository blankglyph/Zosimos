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

Window_Geometry :: struct {
	window: Window_Id,
	generation, serial, last_output: u64,
	extent: protocol.Extent,
	confirmed, desired: protocol.Rect,
	final: bool,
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

// Keep the newest preview even while a client or display is busy. Release
// also records the final position when it matches the last motion sample.
preview_geometry :: proc "contextless" (g: ^Window_Geometry, area: protocol.Rect, final: bool) -> bool {
	if g.generation == 0 || !fits(area, g.extent) { return false }
	g.desired, g.final = area, final
	return true
}

next_geometry :: proc "contextless" (g: ^Window_Geometry, live: bool) -> (Geometry_Change, bool) {
	if g.generation == 0 || g.active != {} || g.desired == g.confirmed || g.serial == max(u64) {
		return {}, false
	}
	resize := g.desired.width != g.confirmed.width || g.desired.height != g.confirmed.height
	if resize && !live && !g.final { return {}, false }
	g.serial += 1
	g.active = {g.window, g.generation, g.serial, g.desired, resize}
	return g.active, true
}

// The caller owns buffer admission and grant retirement. A refusal of an
// older proposal must not erase a newer desired size.
reject_geometry :: proc "contextless" (g: ^Window_Geometry, change: Geometry_Change) -> bool {
	if change == {} || g.active != change || g.pending != {} { return false }
	if g.desired == change.area { g.desired = g.confirmed }
	g.active = {}
	return true
}

// Bind a complete, validated client image or the retained image to the
// controller's exact output transaction before submitting it. Only the
// controller can supply the ticket. The client never chooses placement.
stage_geometry :: proc "contextless" (g: ^Window_Geometry, change: Geometry_Change,
                                     image: protocol.Extent, ticket: render.Output_Ticket) -> bool {
	if change == {} || g.active != change || change.area != g.desired || g.pending != {} ||
	   image != {change.area.width,change.area.height} || ticket.generation != g.generation ||
	   ticket.sequence <= g.last_output || !render.valid_frame(ticket.frame) { return false }
	g.pending, g.last_output = ticket, ticket.sequence
	return true
}

// Call after a definitive output result. Newer motion while in flight does
// not change what was actually presented. Preserve it for the next turn.
finish_geometry :: proc "contextless" (g: ^Window_Geometry, ticket: render.Output_Ticket, presented: bool) -> bool {
	if ticket == {} || ticket != g.pending { return false }
	g.pending = {}
	if !presented { return reject_geometry(g, g.active) }
	g.confirmed = g.active.area
	g.active = {}
	return true
}

// Cancel before submission without rolling back already committed content.
// If a switch may still land, suspend targeting and rebuild from a fresh
// confirmed scene. Output loans remain with their independent owner.
cancel_geometry :: proc "contextless" (g: ^Window_Geometry) {
	if g.pending != {} { g.generation = 0 }
	g.desired = g.confirmed
	g.final, g.active, g.pending = false, {}, {}
}
