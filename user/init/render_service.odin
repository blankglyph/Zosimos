package init

import "os:abi"
import "os:protocol"
import "os:render"
import rt "os:native"

when abi.OFFLINE_KIT {
	RENDER_KEY :: DRIVER_KEY+1
	large_grid, client_grid, route_limited: bool
	render_generation: u64
	render_wait: int

	// Retain only the completion in the renderer's existing reserved
	// slot. Neither a closed scene nor a timeout ends a renderer read.
	collect_renderer :: proc "contextless" () {
		result,rc := rt.wait(render_wait)
		if rc != 0 || result.kind == .None { rt.exit(1) }
		render_wait = 0
		if rt.set_ready(protocol.RENDER_ROLE,true) != 0 { rt.exit(1) }
	}

	// Essential holds and the primary pointer have already been admitted.
	// Probe the entire additional charge, then exchange only idle holds.
	// Init serializes construction. Roll back the set on any refusal.
	reserve_composition :: proc "contextless" () {
		if large_grid { return }
		elf: abi.Image
		if find_image("grid",&elf) != 0 { return }
		cost :: proc "contextless" (pages: int) -> int { return pages+abi.private_tables(pages) }
		// Price the entire upgrade while the two old role keys are still
		// held. The renderer price includes one *matching* scene overlap.
		client_grid = persistent
		for {
			pages,_ := protocol.scene_span(client_grid)
			extra := cost(pages)-cost(protocol.FRONT_PAGES) +
			         protocol.GRID_WINDOWS*(cost(protocol.LARGE_VIEW_PAGES)-cost(protocol.VIEW_PAGES))
			if client_grid { extra += cost(protocol.SCENE_PRIVATE) }
			budget := launch_frames(&elf,.Renderer,protocol.FINAL_PAGES)
			if hold(rt.invoke(abi.SYS_CREATE_RESERVED,abi.FACTORY,RENDER_KEY,budget+extra)) == 0 { break }
			if !client_grid { return }
			client_grid = false
		}
		// Every reservation also sets aside one handle even between
		// launches. Test ordinary capacity before releasing the probe.
		routes := room_for_routes(GRID_ROUTES)
		retire(RENDER_KEY)
		if !routes { client_grid,route_limited = false,true; return }
		// The tentative charge above is gone. Only this complete set of
		// persistent role reservations entitles the scene to use the tier.
		for tier := 1+int(client_grid); tier >= 0; tier -= 1 {
			client_grid,large_grid = tier == 2,tier != 0
			retire(SCENE_KEY)
			for i in 0..<protocol.GRID_WINDOWS { retire(VIEW_KEY+i) }
			if large_grid && reserve_role("grid",.Renderer,RENDER_KEY) != 0 { continue }
			if reserve_role("grid",.Scene,SCENE_KEY) == 0 &&
			   reserve_role("grid-view",.App,VIEW_KEY) == 0 &&
			   reserve_role("grid-view",.App,VIEW_KEY+1) == 0 { return }
			if large_grid { retire(RENDER_KEY) }
		}
		rt.exit(1)
	}

	// Sole init entry, granted only to the current scene. Bind a renderer
	// to the controller lifetime without retaining another init handle.
	render_request :: proc "contextless" (m: ^abi.Message, offers: int) -> int {
		if !large_grid || stopped != .None || scene_service.wait <= 0 { return abi.CLOSED }
		if offers == 0 && m.length == 1 && int(m.bytes[0]) < len(grid.sessions) {
			session := grid.sessions[m.bytes[0]]
			if session <= 0 { return abi.CLOSED }
			return rt.invoke(abi.SYS_CONTROL_ENDPOINT,session,protocol.GRID_SIZE)
		}
		if offers != 1 || m.length != 0 || render_generation == max(u64) { return abi.INVALID }
		if render_wait > 0 { return abi.BUSY }
		// At most two temporary slots. Once START has copied the lease
		// the same slot can hold the outgoing route.
		if !secure_routes(2) { return abi.NO_SPACE }
		lease := rt.accept_endpoint(protocol.RENDER_LIFETIME,abi.REPLY_VALUE)
		if lease <= 0 { return lease }
		worker := launch_role("grid","renderer",.Renderer,RENDER_KEY,lease)
		rt.close(lease)
		if worker <= 0 { return worker }
		handle := rt.invoke(abi.SYS_CONTROL_ENDPOINT,worker,render.COMPOSE)
		render_wait = rt.invoke(abi.SYS_MAKE_WAIT,worker)
		if render_wait <= 0 || rt.set_ready(protocol.RENDER_ROLE,false) != 0 { rt.exit(1) }
		if handle <= 0 { return handle }
		render_generation += 1
		m^ = {length=8}
		copy(m.bytes[:],(cast(^[8]u8)&render_generation)[:])
		return handle
	}
}
