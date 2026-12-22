package compositor

import "os:tiling"

@(private)
eligible_tile :: proc "contextless" (ws: ^Mode_Workspace, id: Window_Id) -> bool {
	for m in ws.members[:ws.count] {
		if m.window == id { return tile_participant(m) }
	}
	return false
}

// This is desired geometry only. The submitted request records which
// lifetime actually reached the display if another edit overtakes it.
@(private)
show_tile :: proc "contextless" (ws: ^Mode_Workspace, id: Window_Id) -> bool {
	if ws.only == id { return true }
	if !invalidate_tile_plan(ws) { return false }
	ws.only = id
	return true
}

maximize_tile :: proc "contextless" (ws: ^Mode_Workspace, id: Window_Id) -> bool {
	if ws.applied != .Tiling || ws.visibility != .Visible ||
	   ws.preference.layout == tiling.MONOCLE || !eligible_tile(ws,id) { return false }
	return show_tile(ws,id)
}

restore_tiles :: proc "contextless" (ws: ^Mode_Workspace) -> bool {
	if ws.preference.layout == tiling.MONOCLE || ws.only == 0 { return false }
	return show_tile(ws,0)
}

// The layout picker can supply the last deliberately selected member.
// A workspace without an active member can also enter via choose_tiles.
choose_monocle :: proc "contextless" (ws: ^Mode_Workspace, id: Window_Id) -> bool {
	if !eligible_tile(ws,id) { return false }
	if ws.preference.layout == tiling.MONOCLE { return show_tile(ws,id) }
	if !choose_tiles(ws,{layout=tiling.MONOCLE}) { return false }
	ws.only = id
	return true
}

leave_monocle :: proc "contextless" (ws: ^Mode_Workspace) -> bool {
	if ws.preference.layout != tiling.MONOCLE { return false }
	return choose_tiles(ws,ws.before_monocle)
}

// Only a committed selection enters here. Highlight, hover and repaint
// never issue placement requests. Admission and focus remain independent.
select_tile :: proc "contextless" (ws: ^Mode_Workspace, workspace: u32, id: Window_Id) -> bool {
	if ws.id != workspace || ws.applied != .Tiling || ws.visibility != .Visible ||
	   !eligible_tile(ws,id) || ws.only == id { return false }
	if ws.preference.layout == tiling.MONOCLE { return show_tile(ws,id) }
	return restore_tiles(ws)
}

// Forget a closed, minimized or reclassified target. In monocle, the
// first remaining tile can be shown without authorizing keyboard input.
@(private)
reconcile_single_tile :: proc "contextless" (ws: ^Mode_Workspace) {
	if ws.only != 0 && !eligible_tile(ws,ws.only) { ws.only = 0 }
	if ws.only == 0 && ws.preference.layout == tiling.MONOCLE {
		for m in ws.members[:ws.count] {
			if tile_participant(m) { ws.only = m.window; break }
		}
	}
}

@(private)
cover_tile :: proc "contextless" (scene: ^Frame_Scene, id: Window_Id) -> bool {
	for p, i in scene.layout.windows[:scene.layout.count] {
		if Window_Id(p.key) == id && p.workspace == scene.workspace {
			scene.views[i].covered = true
			return true
		}
	}
	return false
}
