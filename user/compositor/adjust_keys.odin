package compositor

import "os:protocol"

// Private input fixture. A menu or remapped binding can invoke the same
// named actions. No layout provider gets the underlying key stream.
Adjust_Action :: enum {
	Pass, Consume, Move, Resize, Left, Right, Up, Down, Commit, Cancel,
	Shrink_Master, Grow_Master, Fewer_Masters, More_Masters, Previous, Next, Promote,
}

Adjust_Keys :: struct {
	owned: [len(Keymap{}.held)]bool,
}

// Call after checking the input generation and protected shortcuts, before
// translation. Drain captured releases even after exiting. Only the input
// service schedules repeats of directional actions, never the device.
adjust_key :: proc "contextless" (keys: ^Adjust_Keys, map_state: ^Keymap, event: protocol.Key,
                                 active: bool) -> Adjust_Action {
	code := event.code
	if code >= len(keys.owned) { return .Pass }
	if keys.owned[code] {
		if event.value == 0 { keys.owned[code] = false }
		return .Consume
	}
	k := &map_state.held
	if event.value != 1 || k[code] { return .Pass }
	shift := k[42] || k[54]
	ctrl := k[29] || k[97]
	super := k[125] || k[126]
	action := Adjust_Action.Pass
	if active {
		switch code {
		case 1: action = .Cancel
		case 28,96: action = .Commit
		case 103: action = .Up
		case 105: action = .Left
		case 106: action = .Right
		case 108: action = .Down
		}
	} else if super && !k[56] && !k[100] {
		if ctrl && !shift && code == 28 { action = .Promote }
		if !ctrl && shift {
			switch code {
			case 35: action = .More_Masters
			case 38: action = .Fewer_Masters
			case 36: action = .Next
			case 37: action = .Previous
			}
		}
		if !ctrl && !shift {
			switch code {
			case 65: action = .Move
			case 66: action = .Resize
			case 35: action = .Shrink_Master
			case 38: action = .Grow_Master
			}
		}
	}
	if action != .Pass { keys.owned[code] = true }
	return action
}

// Revalidate after a focus change, input reset or output replacement.
// An adjustment holds no grants and cannot change the authorized target.
Adjust_Target :: struct {
	scene, input, output: u64,
	workspace: u32,
	window: Window_Id,
}

// One adjustment, from its start to its end. A window, output and input
// generation can all outlive several. The workspace issues the serial, so
// a rebuilt geometry record cannot repeat one.
Adjust_Owner :: struct {
	target: Adjust_Target,
	serial: u64,
}

adjust_delta :: proc "contextless" (action: Adjust_Action) -> (axis: int, direction: i64) {
	#partial switch action {
	case .Left:  return 0,-1
	case .Right: return 0,1
	case .Up:    return 1,-1
	case .Down:  return 1,1
	}
	return 0,0
}

Frame_Adjust :: struct {
	target: Adjust_Target,
	serial: u64,
	operation: Adjust_Action,
	edges: bit_set[Frame_Edge],
	low, high, minimum, maximum: [2]i64,
	step: i64,
}

// Content coordinates leave the title bar and reachable controls inside
// the work area. The caller selects the edge(s) from the trusted menu.
begin_frame_adjust :: proc "contextless" (a: ^Frame_Adjust, target: Adjust_Target, operation: Adjust_Action,
                                         ws: ^Mode_Workspace, scene: ^Frame_Scene, g: ^Window_Geometry,
                                         edges: bit_set[Frame_Edge] = {.Right,.Bottom}) -> bool {
	if a.target != {} || !adjust_target_valid(target,ws,scene) || g.window != target.window ||
	   g.generation != target.output || g.extent != scene.extent || g.dragging ||
	   g.active != {} || g.desired != g.confirmed || !fits(g.confirmed,g.extent) ||
	   operation != .Move && operation != .Resize || ws.adjust_serial == max(u64) { return false }
	if operation == .Resize && (edges == {} || .Left in edges && .Right in edges ||
	   .Top in edges && .Bottom in edges || pair_slot(&ws.pairs,g.window) >= 0) { return false }
	member: Mode_Member
	for m in ws.members[:ws.count] { if m.window == g.window { member = m; break } }
	if member.window == 0 || member.minimized || member.maximized ||
	   ws.applied == .Tiling && tile_participant(member) { return false }
	found := false
	for p, i in scene.layout.windows[:scene.layout.count] {
		if p.key != u64(g.window) { continue }
		v := scene.views[i]
		if v.covered || v.content.area != g.confirmed || v.image != {g.confirmed.width,g.confirmed.height} {
			return false
		}
		found = true
	}
	if !found { return false }
	edge, title, menu, grip := frame_dimensions(scene.metrics)
	work := scene.work
	next := Frame_Adjust{target=target,operation=operation,edges=edges,
	                     low={i64(work.x)+edge,i64(work.y)+edge+title},
	                     high={i64(work.x)+i64(work.width)-edge,i64(work.y)+i64(work.height)-edge},
	                     step=max(1,(8*i64(scene.metrics.percent)+99)/100)}
	origin := [2]i64{i64(g.confirmed.x),i64(g.confirmed.y)}
	size := [2]i64{i64(g.confirmed.width),i64(g.confirmed.height)}
	for d in 0..<2 {
		next.minimum[d] = max(i64(member.minimum[d]),menu+grip if d == 0 else 1)
		next.maximum[d] = i64(member.maximum[d]) if member.maximum[d] != 0 else i64(max(u32))
		if origin[d] < next.low[d] || origin[d]+size[d] > next.high[d] ||
		   size[d] < next.minimum[d] || size[d] > next.maximum[d] { return false }
	}
	if !preview_geometry(g,g.confirmed,false) { return false }
	ws.adjust_serial += 1
	next.serial = ws.adjust_serial
	g.owner = {target,next.serial}
	a^ = next
	return true
}

// Check before changing geometry, including to cancel it. An adjustment
// that was already revoked can still have an unread key, release or loss.
// By then the same record may be serving another one.
adjust_owns :: proc "contextless" (a: ^Frame_Adjust, g: ^Window_Geometry) -> bool {
	return a.target != {} && g.dragging && g.owner == {a.target,a.serial}
}

adjust_target_valid :: proc "contextless" (t: Adjust_Target, ws: ^Mode_Workspace, scene: ^Frame_Scene) -> bool {
	return t.scene != 0 && t.input != 0 && t.output != 0 && t.workspace != 0 && t.window != 0 &&
	       t.scene == ws.scene && t.scene == scene.layout.generation && t.workspace == ws.id &&
	       t.workspace == scene.workspace && t.output == ws.output && ws.visibility == .Visible &&
	       ws.ticket == {} && ws.base != 0 && scene.layout.revision == ws.base &&
	       scene.work == ws.work && scene.metrics == ws.metrics
}

// Direct nudges use the same begin/step/commit sequence. Keep only the
// latest desired rectangle. Geometry owns admission and late replies.
adjust_frame :: proc "contextless" (a: ^Frame_Adjust, current: Adjust_Target, g: ^Window_Geometry,
                                   action: Adjust_Action, fine := false) -> bool {
	if !adjust_owns(a,g) {
		a^ = {}
		return false
	}
	if current != a.target || action == .Cancel {
		a^ = {}
		return escape_geometry(g)
	}
	if action == .Commit {
		a^ = {}
		return preview_geometry(g,g.desired,true)
	}
	d, sign := adjust_delta(action)
	if sign == 0 { return false }
	delta := sign*(1 if fine else a.step)
	r := g.desired
	pos := [2]i64{i64(r.x),i64(r.y)}
	size := [2]i64{i64(r.width),i64(r.height)}
	if a.operation == .Move {
		pos[d] = clamp(pos[d]+delta,a.low[d],a.high[d]-size[d])
	} else if (d == 0 && .Left in a.edges) || (d == 1 && .Top in a.edges) {
		end := pos[d]+size[d]
		size[d] = clamp(size[d]-delta,a.minimum[d],min(a.maximum[d],end-a.low[d]))
		pos[d] = end-size[d]
	} else if (d == 0 && .Right in a.edges) || (d == 1 && .Bottom in a.edges) {
		size[d] = clamp(size[d]+delta,a.minimum[d],min(a.maximum[d],a.high[d]-pos[d]))
	} else { return false }
	return preview_geometry(g,{u32(pos[0]),u32(pos[1]),u32(size[0]),u32(size[1])},false)
}

direct_frame_step :: proc "contextless" (t: Adjust_Target, operation, direction: Adjust_Action,
                                       ws: ^Mode_Workspace, scene: ^Frame_Scene, g: ^Window_Geometry,
                                       fine := false, edges: bit_set[Frame_Edge] = {.Right,.Bottom}) -> bool {
	a: Frame_Adjust
	if !begin_frame_adjust(&a,t,operation,ws,scene,g,edges) { return false }
	if !adjust_frame(&a,t,g,direction,fine) {
		adjust_frame(&a,t,g,.Cancel)
		return false
	}
	return adjust_frame(&a,t,g,.Commit)
}
