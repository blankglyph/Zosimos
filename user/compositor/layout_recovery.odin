package compositor

import "os:protocol"

// Private supervisor storage, one record per workspace in this session.
// Association numbers refer to surviving supervisor bindings. They must
// never be recycled for a replacement client. They confer no authority.
Recovery_Client :: struct {
	association: u64,
	key: Window_Key,
	minimized: bool,
}

Layout_Revision :: struct {
	session, scene, revision: u64,
	workspace: u32,
}

Saved_Member :: struct {
	association: u64,
	floating: Mode_Box,
	stack, group: u32, // One-based from the back. Zero stack means minimized.
	area: protocol.Rect,
}

POLICY_CAPACITY :: 256 // Diagnostic limit, not an installation interface.
Policy_Record :: struct {
	stamp: Layout_Revision,
	provider: u64,
	version: u32,
	count: int,
	bytes: [POLICY_CAPACITY]u8,
}

Layout_Checkpoint :: struct {
	stamp: Layout_Revision,
	extent: protocol.Extent,
	provider: u64, // Zero for a stateless policy.
	count: int,
	members: [len(Layout{}.windows)]Saved_Member,
	policy: Policy_Record,
}

@(private)
valid_clients :: proc "contextless" (scene: u64, clients: []Recovery_Client) -> bool {
	if scene == 0 || len(clients) > len(Layout{}.windows) { return false }
	for c, i in clients {
		if c.association == 0 || c.key.scene != scene || c.key.owner == 0 || c.key.window == 0 { return false }
		for prior in clients[:i] {
			if c.association == prior.association || c.key.window == prior.key.window { return false }
		}
	}
	return true
}

@(private)
valid_checkpoint :: proc "contextless" (saved: ^Layout_Checkpoint) -> bool {
	r := saved.stamp
	if r.session == 0 || r.workspace == 0 || r.scene == 0 || r.revision == 0 ||
	   saved.extent[0] == 0 || saved.extent[1] == 0 ||
	   saved.count < 0 || saved.count > len(saved.members) { return false }
	visible, highest := u32(0),u32(0)
	for m, i in saved.members[:saved.count] {
		if m.association == 0 { return false }
		width, height := m.floating.image[0],m.floating.image[1]
		if m.floating != {} && (width == 0 || height == 0 || width > u32(max(u16)) ||
		   u64(width)*u64(height) > u64(max(u32))) { return false }
		for prior in saved.members[:i] {
			if prior.association == m.association || m.stack != 0 && prior.stack == m.stack { return false }
		}
		if m.stack == 0 {
			if m.area != {} { return false }
		} else {
			if !fits(m.area,saved.extent) { return false }
			visible += 1
			highest = max(highest,m.stack)
		}
	}
	return visible == highest
}

// The supervisor supplies the acknowledged revision and associations in
// policy slot order. Neither a preview nor a submitted frame is a commit.
// A new common record always invalidates the previous optional data.
checkpoint_layout :: proc "contextless" (saved: ^Layout_Checkpoint, stamp: Layout_Revision,
                                        ws: ^Mode_Workspace, confirmed: ^Frame_Scene,
                                        clients: []Recovery_Client, provider: u64 = 0) -> bool {
	old := saved.stamp
	if old != {} && (stamp.session != old.session || stamp.workspace != old.workspace ||
	   stamp.scene < old.scene || stamp.scene == old.scene && stamp.revision <= old.revision) { return false }
	layout := &confirmed.layout
	if ws.ticket != {} || ws.id != stamp.workspace || ws.scene != stamp.scene || ws.base != stamp.revision ||
	   confirmed.workspace != ws.id || layout.generation != stamp.scene || layout.revision != stamp.revision ||
	   layout.count < 0 || layout.count > len(layout.windows) || ws.count != len(clients) ||
	   !valid_clients(stamp.scene,clients) { return false }
	next := Layout_Checkpoint{stamp=stamp,extent=confirmed.extent,count=len(clients),provider=provider}
	visible := 0
	for c, i in clients {
		m := ws.members[i]
		if m.window != c.key.window || m.minimized != c.minimized ||
		   m.suspended_owner != 0 && m.suspended_owner != c.key.owner { return false }
		dst := &next.members[i]
		dst.association, dst.floating = c.association,ws.floating[i]
		if c.minimized { continue }
		for p, j in layout.windows[:layout.count] {
			if p.key == u64(c.key.window) && p.workspace == ws.id {
				dst.stack, dst.group, dst.area = u32(j+1),p.group,p.area
				break
			}
		}
		if dst.stack == 0 { return false }
		visible += 1
	}
	if visible != layout.count || !valid_checkpoint(&next) { return false }
	saved^ = next
	return true
}

// Optional, asynchronous and bounded. The provider identity comes from
// the supervisor's binding. Only its policy knows the payload format.
checkpoint_policy :: proc "contextless" (saved: ^Layout_Checkpoint, stamp: Layout_Revision,
                                        provider: u64, version: u32, bytes: []u8) -> bool {
	if saved.stamp != stamp || !valid_checkpoint(saved) || saved.policy.count != 0 ||
	   provider != saved.provider || provider == 0 || version == 0 || len(bytes) == 0 || len(bytes) > POLICY_CAPACITY { return false }
	saved.policy = {stamp=stamp,provider=provider,version=version,count=len(bytes)}
	copy(saved.policy.bytes[:],bytes)
	return true
}

Recovery_Plan :: struct {
	source: Layout_Revision, // Zero when using the built-in fallback.
	scene: u64,
	workspace: u32,
	work: protocol.Rect,
	count: int,
	members: [len(Layout{}.windows)]Mode_Member,
	floating: [len(Layout{}.windows)]Mode_Box,
	visible: int,
	stack: [len(Layout{}.windows)]Placement,
	slots: [len(Layout{}.windows)]u64, // Old policy slot to fresh window name.
}

Recovery_Result :: enum { Invalid, Defaults, Saved }

// Plan against the current live set, including later arrivals. Never
// inherit a name, owner, input route, image mapping or pending gesture.
recover_layout :: proc "contextless" (plan: ^Recovery_Plan, saved: ^Layout_Checkpoint,
                                     session, scene: u64, workspace: u32, work: protocol.Rect,
                                     clients: []Recovery_Client) -> Recovery_Result {
	if session == 0 || workspace == 0 || !fits(work,{max(u32),max(u32)}) ||
	   !valid_clients(scene,clients) { return .Invalid }
	next := Recovery_Plan{scene=scene,workspace=workspace,work=work}
	use := saved != nil && valid_checkpoint(saved) && saved.stamp.session == session &&
	       saved.stamp.workspace == workspace
	if use && saved.stamp.scene >= scene { return .Invalid }
	if use { next.source = saved.stamp }
	seen: [len(next.members)]bool
	ranks: [len(next.members)]u32
	n := saved.count if use else 0
	// Preserve policy order independently of stacking order.
	for i in 0..<n+len(clients) {
		c: Recovery_Client
		hint: Saved_Member
		if i < n {
			hint = saved.members[i]
			for live, j in clients {
				if live.association == hint.association {
					c, seen[j], next.slots[i] = live,true,u64(live.key.window)
					break
				}
			}
			if c == {} { continue }
		} else {
			j := i-n
			if seen[j] { continue }
			c = clients[j]
		}
		m := &next.members[next.count]
		m.window, m.minimized = c.key.window,c.minimized || hint.association != 0 && hint.stack == 0
		next.floating[next.count] = hint.floating
		next.count += 1
		if m.minimized { m.suspended_owner = c.key.owner; continue }
		area := hint.area
		if area == {} {
			// A reachable starting point even if every hint is missing.
			area = {work.x,work.y,min(work.width,640),min(work.height,480)}
		}
		area.width, area.height = min(area.width,work.width),min(area.height,work.height)
		area.x = clamp(area.x,work.x,work.x+work.width-area.width)
		area.y = clamp(area.y,work.y,work.y+work.height-area.height)
		// Keep stacking independent of tile order. New arrivals follow survivors.
		at := next.visible
		rank := hint.stack if hint.stack != 0 else max(u32)
		for at > 0 && ranks[at-1] > rank {
			next.stack[at], ranks[at] = next.stack[at-1], ranks[at-1]
			at -= 1
		}
		next.stack[at] = {u64(c.key.window),workspace,hint.group,area}
		ranks[at] = rank
		next.visible += 1
	}
	plan^ = next
	return .Saved if use else .Defaults
}

// Copy the matching payload into policy-owned scratch. No mutable alias
// into the supervisor record escapes. On policy-only restart the live
// controller supplies its confirmed revision. After controller replacement
// use the validated recovery plan's source revision.
recover_policy :: proc "contextless" (saved: ^Layout_Checkpoint, source: Layout_Revision,
                                     provider: u64, version: u32, dst: []u8) -> int {
	if saved == nil || source == {} || saved.stamp != source ||
	   saved.provider != provider || !valid_checkpoint(saved) { return 0 }
	p := &saved.policy
	if p.stamp != source || p.provider != provider || provider == 0 || version == 0 ||
	   p.version != version || p.count <= 0 || p.count > len(p.bytes) || p.count > len(dst) { return 0 }
	copy(dst,p.bytes[:p.count])
	return p.count
}

// Stage only newly admitted bindings. A delayed client can join on a
// later pass. The caller must still present and confirm this scratch
// scene before activating a target. Overlay private groups after layout.
recovery_scene :: proc "contextless" (dst: ^Frame_Scene, plan: ^Recovery_Plan, extent: protocol.Extent,
                                     metrics: Frame_Metrics, ready: []Frame_Binding, base: u64 = 0) -> bool {
	if dst.layout.generation != plan.scene || dst.workspace != 0 && dst.workspace != plan.workspace ||
	   plan.visible < 0 || plan.visible > len(plan.stack) || len(ready) > plan.visible { return false }
	order: [len(plan.stack)]Frame_Position
	groups: [len(plan.stack)]u32
	n := 0
	for p in plan.stack[:plan.visible] {
		for b in ready {
			if p.key != u64(b.window) { continue }
			if p.area.x > u32(max(i32)) || p.area.y > u32(max(i32)) { return false }
			order[n],groups[n] = {b.window,{i32(p.area.x),i32(p.area.y)}},p.group
			n += 1
			break
		}
	}
	// A delayed redraw may add a ready member, never drop a sibling.
	for old in dst.layout.windows[:dst.layout.count] {
		found := false
		for b in ready { if old.key == u64(b.window) { found = true; break } }
		if !found { return false }
	}
	if n != len(ready) || !arrange_frames(dst,plan.scene,base,extent,plan.work,
	                                      metrics,ready,order[:n],plan.workspace) { return false }
	for &p, i in dst.layout.windows[:n] { p.group = groups[i] }
	return true
}
