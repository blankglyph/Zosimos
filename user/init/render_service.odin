package init

import "os:abi"
import "os:protocol"
import "os:render"
import rt "os:native"

when abi.OFFLINE_KIT {
	RENDER_KEY :: DRIVER_KEY+1
	large_grid: bool
	render_generation: u64

	// Essential holds and the primary pointer have already been admitted.
	// Probe the entire additional charge, then exchange only idle holds.
	// Init serializes construction. Roll back the set on any refusal.
	reserve_composition :: proc "contextless" () {
		if large_grid { return }
		elf: abi.Image
		if find_image("grid",&elf) != 0 { return }
		cost :: proc "contextless" (pages: int) -> int { return pages+abi.private_tables(pages) }
		extra := cost(protocol.LARGE_SCENE_PAGES)-cost(protocol.FRONT_PAGES) +
		         protocol.GRID_WINDOWS*(cost(protocol.LARGE_VIEW_PAGES)-cost(protocol.VIEW_PAGES))
		budget := launch_frames(&elf,.Renderer,protocol.FINAL_PAGES)
		if hold(rt.invoke(abi.SYS_CREATE_RESERVED,abi.FACTORY,RENDER_KEY,budget+extra)) != 0 { return }
		// Every reservation also sets aside one handle even between
		// launches. Test ordinary capacity before releasing the probe.
		routes := room_for_routes(GRID_ROUTES)
		retire(RENDER_KEY)
		if !routes { return }
		for attempt in 0..<2 {
			large_grid = attempt == 0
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
		// At most two temporary slots. Once START has copied the lease
		// the same slot can hold the outgoing route.
		if !room_for_routes(2) { return abi.NO_SPACE }
		lease := rt.accept_endpoint(protocol.RENDER_LIFETIME,abi.REPLY_VALUE)
		if lease <= 0 { return lease }
		worker := launch_role("grid","renderer",.Renderer,RENDER_KEY,lease)
		rt.close(lease)
		if worker <= 0 { return worker }
		defer rt.close(worker)
		handle := rt.invoke(abi.SYS_CONTROL_ENDPOINT,worker,render.COMPOSE)
		if handle <= 0 { return handle }
		render_generation += 1
		m^ = {length=8}
		copy(m.bytes[:],(cast(^[8]u8)&render_generation)[:])
		return handle
	}
}
