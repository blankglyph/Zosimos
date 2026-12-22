package init

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"
import "os:render"

// Headless test only. Two controller-owned objects occupy the first slots
// in an empty store. The worker has no factory, input or display authority.
when abi.OBJECT_TEST {
	Render_Page :: [abi.PAGE/size_of(protocol.RGB)]protocol.RGB
	RENDER_DST :: abi.PROBE_BASE+abi.PROBE_STRIDE

	render_child :: proc "contextless" (mode: Probe_Mode) -> ! {
		src := cast(^Render_Page)uintptr(abi.PROBE_BASE)
		dst := cast(^Render_Page)uintptr(RENDER_DST)
		m := rt.receive()
		job, ok := render.decode(m)
		binding: render.Job_Id
		start := rt.startup()
		if start.data_len != 1+size_of(binding) { rt.exit(1) }
		copy((cast(^[size_of(binding)]u8)&binding)[:], start.data[1:start.data_len])
		stack: [len(render.Job{}.layers)]render.Surface
		if !ok || job.id != binding || !render.bind_layers(&job, src[:], dst[:], &stack) { rt.exit(1) }
		w := int(job.extent[0])
		for y in 0..<int(job.extent[1]) {
			render.compose_row(stack[:job.count], 0, u32(y), dst[y*w:][:w], {})
			if mode == .Render_Fault && y == 1 {
				// A renderer bug must fault instead of corrupting the retained image.
				intrinsics.volatile_store(&src[0][0], u8(255))
				rt.exit(1)
			}
		}
		render.complete(m, job.id)
		rt.reply(0)
		rt.exit(0)
	}

	// Independent oracle for a lower window and a covering window moving
	// one pixel up and left. Include the edges it exposes on the old base.
	check_output_pixels :: proc "contextless" (frame: []protocol.RGB, moved: bool) {
		left, top := 3, 2
		if moved { left, top = 2, 1 }
		for p, i in frame[:35] {
			x, y := i%7, i/7
			expected := 0
			if x < 4 && y < 3 { expected = 1+y*4+x }
			if x >= left && x < left+4 && y >= top && y < top+3 { expected = 13+(y-top)*4+x-left }
			if p != {u8(expected),0,0} { rt.exit(1) }
		}
	}

	check_render_recovery :: proc "contextless" (elf: ^abi.Image) {
		src := build_object(abi.PROBE_CREATE, abi.FACTORY, 1)
		dst := build_object(abi.PROBE_CREATE, abi.FACTORY, 1)
		writer := rt.invoke(abi.PROBE_MAP, abi.FACTORY, src, abi.R|abi.W)
		source, output: protocol.Frame_Lease
		image, ok := protocol.begin_frame_write(&source, u64(writer), u64(src))
		if src <= 0 || dst <= 0 || writer <= 0 || !ok { rt.exit(1) }
		pixels := cast(^Render_Page)uintptr(abi.PROBE_BASE)
		for &p, i in pixels[:24] { p = {u8(i+1),0,0} }
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, writer) != 0 ||
		   !protocol.submit_frame(&source, image) { rt.exit(1) }

		job := render.Job{version=render.VERSION, extent={7,5}, count=2}
		job.id = {scene=1, revision=1, source=image}
		job.layers[0] = {{0,0,4,3}, 0}
		job.layers[1] = {{3,2,4,3}, 12}
		a, b: [35]protocol.RGB
		pair, ready := render.start_output(1, job.extent, a[:], b[:])
		if !ready { rt.exit(1) }
		// Keep one controller read grant across all workers so the source
		// cannot return to a writer between the failed frame and its retry.
		retained := rt.invoke(abi.PROBE_MAP, abi.FACTORY, src, abi.R)
		if !protocol.accept_frame(&source, image, []int{retained}) { rt.exit(1) }
		for mode, step in ([3]Probe_Mode{.Render, .Render_Fault, .Render}) {
			if step > 0 {
				job.id.revision = 2
				job.layers[1].area = {2,1,4,3}
			}
			child := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
			if child <= 0 || load(child, elf) != 0 { rt.exit(1) }
			read := rt.invoke(abi.PROBE_MAP, child, src, abi.R)
			write := rt.invoke(abi.PROBE_MAP, child, dst, abi.R|abi.W)
			id, fresh := protocol.begin_frame_write(&output, u64(write), u64(dst))
			if write <= 0 || !fresh || !protocol.lend_frame(&source, image, retained, read) { rt.exit(1) }
			job.id.output = id
			start := cast(^abi.Startup)uintptr(abi.BUFFER)
			start^ = {version=abi.VERSION, data_len=1+size_of(job.id)}
			start.data[0] = u8(mode)
			binding := transmute([size_of(job.id)]u8)job.id
			copy(start.data[1:], binding[:])
			if rt.invoke(abi.SYS_START, child, int(elf.entry)) != 0 { rt.exit(1) }
			route := rt.invoke(abi.SYS_CONTROL_ENDPOINT, child, render.COMPOSE)
			watch := rt.invoke(abi.SYS_MAKE_WAIT, child)
			if route <= 0 || watch <= 0 { rt.exit(1) }

			m := rt.message()
			render.encode(m, &job)
			request := rt.submit(route, abi.REPLY_VALUE)
			if request <= 0 { rt.exit(1) }
			m^ = {} // The pending request owns a snapshot.
			_, wait_rc := rt.wait_events([]int{request})
			result, rc := rt.collect(request)
			if wait_rc != 0 || rc != 0 { rt.exit(1) }
			matched := result.kind == .Replied && result.value == 0 && render.matches(m, job.id)
			ended, status := rt.wait(watch)
			if status != 0 || rt.close(route) != 0 ||
			   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, read) != abi.CLOSED ||
			   !protocol.finish_frame_read(&source, image, read) ||
			   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, dst, write) != abi.CLOSED { rt.exit(1) }
			if mode == .Render_Fault {
				if result.kind != .Unknown || ended.kind != .Faulted || ended.fault.vector != abi.PAGE_FAULT ||
				   ended.fault.address != abi.PROBE_BASE || ended.fault.error_code != 7 ||
				   !protocol.discard_frame(&output, id) || !protocol.collect_frame_release(&output, id) { rt.exit(1) }
				// Two new rows and the old third row coexist in the abandoned
				// backing. The confirmed output must still be entirely old.
				inspect := rt.invoke(abi.PROBE_MAP, abi.FACTORY, dst, abi.R)
				partial := cast(^Render_Page)uintptr(RENDER_DST)
				if inspect <= 0 || partial[0] != {1,0,0} || partial[9] != {13,0,0} ||
				   partial[17] != {13,0,0} || rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, dst, inspect) != 0 { rt.exit(1) }
				check_output_pixels(pair.front, false)
				continue
			}
			if !matched || ended.kind != .Exited || ended.exit_code != 0 || !protocol.submit_frame(&output, id) {
				rt.exit(1)
			}

			reader := rt.invoke(abi.PROBE_MAP, abi.FACTORY, dst, abi.R)
			if reader <= 0 || !protocol.accept_frame(&output, id, []int{reader}) { rt.exit(1) }
			frame := cast(^Render_Page)uintptr(RENDER_DST)
			check_output_pixels(frame[:], step > 0)
			ticket := render.Output_Ticket{pair.generation, job.id.revision, id}
			damage: protocol.Regions
			damage.count, damage.rects[0] = 1, {0,0,7,5}
			if step > 0 {
				damage.count = 2
				damage.rects[0], damage.rects[1] = {3,2,4,3}, {2,1,4,3}
			}
			if !render.stage_output(&pair, ticket, pair.confirmed, frame[:], 7, &damage) ||
			   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, dst, reader) != 0 ||
			   !protocol.finish_frame_read(&output, id, reader) ||
			   !protocol.collect_frame_release(&output, id) { rt.exit(1) }
			// Releasing the renderer's loan must not publish the staged image.
			if step > 0 { check_output_pixels(pair.front, false) }
			if !render.finish_output(&pair, ticket, true) { rt.exit(1) }
			check_output_pixels(pair.front, step > 0)
		}
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, retained) != 0 ||
		   !protocol.finish_frame_read(&source, image, retained) || !protocol.collect_frame_release(&source, image) ||
		   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, src) != 0 ||
		   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, dst) != 0 { rt.exit(1) }
	}
}
