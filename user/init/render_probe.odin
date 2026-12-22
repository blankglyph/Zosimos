package init

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"
import "os:render"

// Only the diagnostic factory knows the slot of each allocation. The
// worker gets immutable startup bindings and no factory or device authority.
when abi.OBJECT_TEST {
	Render_Page :: [abi.PAGE/size_of(protocol.RGB)]protocol.RGB
	RENDER_DST :: abi.PROBE_BASE+abi.PROBE_STRIDE

	Render_Input :: struct {
		account: ^render.Buffer_Account,
		slot, pixels: int,
	}

	Render_Binding :: struct {
		id: render.Job_Id,
		count, dst, capacity: int,
		frames: [len(render.Job_Id{}.reads)]protocol.Frame_Id,
		slots, lengths: [len(render.Job_Id{}.reads)]int,
	}
	#assert(1+size_of(Render_Binding) <= len(abi.Payload))

	render_pixels :: proc "contextless" (slot, n: int) -> []protocol.RGB {
		if slot < 0 || slot >= abi.PROBE_SLOTS || n <= 0 || n > abi.PROBE_STRIDE/size_of(protocol.RGB) { rt.exit(1) }
		base := uintptr(abi.PROBE_BASE+slot*abi.PROBE_STRIDE)
		return (cast([^]protocol.RGB)base)[:n]
	}

	render_child :: proc "contextless" (mode: Probe_Mode) -> ! {
		b: Render_Binding
		start := rt.startup()
		if start.data_len != 1+size_of(b) { rt.exit(1) }
		copy((cast(^[size_of(b)]u8)&b)[:], start.data[1:start.data_len])
		sources: [len(b.frames)]render.Source
		if b.count <= 0 || b.count > len(sources) { rt.exit(1) }
		for &s, i in sources[:b.count] {
			s = {b.id.reads[i], b.frames[i], render_pixels(b.slots[i], b.lengths[i])}
		}
		dst := render_pixels(b.dst, b.capacity)
		m := rt.receive()
		job, ok := render.decode(m)
		stack: [len(render.Job{}.layers)]render.Bound_Layer
		if !ok || job.id != b.id || !render.bind_layers(&job, sources[:b.count], dst, &stack) { rt.exit(1) }
		w := int(job.extent[0])
		fault_row := 1 if b.count == 1 else int(job.extent[1])/2
		for y in 0..<int(job.extent[1]) {
			render.compose_row(stack[:job.count], 0, u32(y), dst[y*w:][:w], {})
			if mode == .Render_Fault && y == fault_row {
				// A renderer bug must fault instead of corrupting the retained image.
				intrinsics.volatile_store(&sources[b.count-1].pixels[0][0], u8(255))
				rt.exit(1)
			}
		}
		render.complete(m, job.id)
		rt.reply(0)
		rt.exit(0)
	}

	// Rollback withdraws live grants. After confirmed worker exit the kernel
	// already removed them. Only then may the corresponding lease advance.
	finish_reads :: proc "contextless" (inputs: []Render_Input, b: ^Render_Binding, exited: bool) {
		for input, i in inputs {
			a, read := input.account, int(b.id.reads[i])
			expected := abi.CLOSED if exited else 0
			if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, a.object, read) != expected ||
			   !protocol.finish_frame_read(&a.lease, b.frames[i], read) { rt.exit(1) }
		}
	}

	lend_inputs :: proc "contextless" (child: int, inputs: []Render_Input, b: ^Render_Binding) -> bool {
		if len(inputs) == 0 || len(inputs) > len(b.frames) { return false }
		b.id.reads = {}
		for input, i in inputs {
			a := input.account
			read := rt.invoke(abi.PROBE_MAP, child, a.object, abi.R)
			if read <= 0 || !protocol.lend_frame(&a.lease, b.frames[i], a.lease.readers[0], read) {
				if read > 0 && rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, a.object, read) != 0 { rt.exit(1) }
				finish_reads(inputs[:i], b, false)
				return false
			}
			b.id.reads[i] = u64(read)
		}
		b.count = len(inputs)
		return true
	}

	// Both the snapshot and independent grants follow the same worker path.
	run_render :: proc "contextless" (elf: ^abi.Image, job: ^render.Job, inputs: []Render_Input,
	                                  dst: ^render.Buffer_Account, slot: int, mode: Probe_Mode, conflict := false) {
		b := Render_Binding{id=job.id, dst=slot, capacity=dst.pages*abi.PAGE/size_of(protocol.RGB)}
		if len(inputs) > len(b.frames) { rt.exit(1) }
		for input, i in inputs {
			a := input.account
			if a.object == dst.object || input.pixels > a.pages*abi.PAGE/size_of(protocol.RGB) ||
			   a.lease.id.allocation != u64(a.object) || a.lease.phase != .Reading { rt.exit(1) }
			b.frames[i], b.slots[i], b.lengths[i] = a.lease.id, input.slot, input.pixels
		}
		if !render.valid_layout(job, b.lengths[:len(inputs)], b.capacity) { rt.exit(1) }
		child := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
		if child <= 0 || load(child, elf) != 0 { rt.exit(1) }
		if conflict {
			// Occupy just the last mapping. Retrying on the same child
			// exercises withdrawal of every earlier provisional grant.
			last := inputs[len(inputs)-1].account.object
			block := rt.invoke(abi.PROBE_MAP, child, last, abi.R)
			if block <= 0 || lend_inputs(child, inputs, &b) ||
			   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, last, block) != 0 { rt.exit(1) }
		}
		if !lend_inputs(child, inputs, &b) { rt.exit(1) }
		write := rt.invoke(abi.PROBE_MAP, child, dst.object, abi.R|abi.W)
		id, fresh := protocol.begin_frame_write(&dst.lease, u64(write), u64(dst.object))
		if write <= 0 || !fresh { rt.exit(1) }
		b.id.output = id
		job.id = b.id
		start := cast(^abi.Startup)uintptr(abi.BUFFER)
		start^ = {version=abi.VERSION, data_len=1+size_of(b)}
		start.data[0] = u8(mode)
		data := transmute([size_of(b)]u8)b
		copy(start.data[1:], data[:])
		if rt.invoke(abi.SYS_START, child, int(elf.entry)) != 0 { rt.exit(1) }
		route := rt.invoke(abi.SYS_CONTROL_ENDPOINT, child, render.COMPOSE)
		watch := rt.invoke(abi.SYS_MAKE_WAIT, child)
		if route <= 0 || watch <= 0 { rt.exit(1) }
		m := rt.message()
		render.encode(m, job)
		request := rt.submit(route, abi.REPLY_VALUE)
		if request <= 0 { rt.exit(1) }
		m^ = {}
		_, wait_rc := rt.wait_events([]int{request})
		result, rc := rt.collect(request)
		if wait_rc != 0 || rc != 0 { rt.exit(1) }
		matched := result.kind == .Replied && result.value == 0 && render.matches(m, job.id)
		ended, status := rt.wait(watch)
		if status != 0 || rt.close(route) != 0 ||
		   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, dst.object, write) != abi.CLOSED { rt.exit(1) }
		finish_reads(inputs, &b, true)
		if mode == .Render_Fault {
			address := abi.PROBE_BASE+inputs[len(inputs)-1].slot*abi.PROBE_STRIDE
			if result.kind != .Unknown || ended.kind != .Faulted || ended.fault.vector != abi.PAGE_FAULT ||
			   ended.fault.address != u64(address) || ended.fault.error_code != 7 ||
			   !protocol.discard_frame(&dst.lease, id) || !protocol.collect_frame_release(&dst.lease, id) { rt.exit(1) }
		} else if !matched || ended.kind != .Exited || ended.exit_code != 0 || !protocol.submit_frame(&dst.lease, id) {
			rt.exit(1)
		}
	}

	// At the budget peak the old display and app reads are still live.
	// Use the newly sized app, two terminal fronts and the recovery output.
	check_direct_render :: proc "contextless" (elf: ^abi.Image, ledger: []render.Buffer_Account) {
		w :: 1920
		h :: 1080
		tw :: protocol.WINDOW_WIDTH
		th :: protocol.WINDOW_HEIGHT
		inputs := [3]Render_Input{{&ledger[7],7,w*h}, {&ledger[1],1,tw*th}, {&ledger[3],3,tw*th}}
		dst := &ledger[9]
		job := render.Job{version=render.VERSION, extent={w,h}, count=3, id={scene=2,revision=1}}
		job.layers[0] = {{0,0,w,h},0,0,0}
		// Park part of the left window beyond the output. Its source
		// still has full-width rows across fault and retry.
		crop :: 93
		job.layers[1] = {{0,0,tw-crop,th},crop,1,tw}
		job.layers[2] = {{320,120,tw,th},0,2,0}
		for input, i in inputs {
			a := input.account
			writer := rt.invoke(abi.PROBE_MAP, abi.FACTORY, a.object, abi.R|abi.W)
			id, ok := protocol.begin_frame_write(&a.lease, u64(writer), u64(a.object))
			if writer <= 0 || !ok { rt.exit(1) }
			for &p, j in render_pixels(input.slot, input.pixels) {
				p = {u8(i+1),u8(j),u8(j>>8)}
			}
			if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, a.object, writer) != 0 ||
			   !protocol.submit_frame(&a.lease, id) { rt.exit(1) }
			retained := rt.invoke(abi.PROBE_MAP, abi.FACTORY, a.object, abi.R)
			if !protocol.accept_frame(&a.lease, id, []int{retained}) { rt.exit(1) }
		}
		run_render(elf, &job, inputs[:], dst, 9, .Render_Fault, conflict=true)
		failed := job.id
		run_render(elf, &job, inputs[:], dst, 9, .Render)
		for _, i in inputs {
			if job.id.reads[i] == failed.reads[i] { rt.exit(1) }
		}
		reader := rt.invoke(abi.PROBE_MAP, abi.FACTORY, dst.object, abi.R)
		if !protocol.accept_frame(&dst.lease, job.id.output, []int{reader}) { rt.exit(1) }

		// Retire one source and overwrite it while both other sources and
		// the completed output are still held. Display reads final pixels.
		release_image(inputs[1].account)
		reuse := rt.invoke(abi.PROBE_MAP, abi.FACTORY, inputs[1].account.object, abi.R|abi.W)
		if reuse <= 0 || rt.invoke(abi.PROBE_MAP, abi.FACTORY, inputs[2].account.object, abi.R|abi.W) != abi.BUSY {
			rt.exit(1)
		}
		reused := inputs[1].account
		next, ok := protocol.begin_frame_write(&reused.lease, u64(reuse), u64(reused.object))
		if !ok { rt.exit(1) }
		intrinsics.volatile_store(&render_pixels(1, tw*th)[0][0], u8(99))
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, reused.object, reuse) != 0 ||
		   !protocol.discard_frame(&reused.lease, next) || !protocol.collect_frame_release(&reused.lease, next) { rt.exit(1) }
		for p, i in render_pixels(9, w*h) {
			x, y := i%w, i/w
			tag, index := 1, i
			if x < tw-crop && y < th { tag, index = 2, y*tw+x+crop }
			if x >= 320 && x < 320+tw && y >= 120 && y < 120+th {
				tag, index = 3, (y-120)*tw+x-320
			}
			if p != {u8(tag),u8(index),u8(index>>8)} { rt.exit(1) }
		}
		release_image(inputs[0].account)
		release_image(inputs[2].account)
		release_image(dst)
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
		source := render.Buffer_Account{object=src,pages=1}
		output := render.Buffer_Account{object=dst,pages=1}
		image, ok := protocol.begin_frame_write(&source.lease, u64(writer), u64(src))
		if src <= 0 || dst <= 0 || writer <= 0 || !ok { rt.exit(1) }
		pixels := cast(^Render_Page)uintptr(abi.PROBE_BASE)
		for &p, i in pixels[:24] { p = {u8(i+1),0,0} }
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, writer) != 0 ||
		   !protocol.submit_frame(&source.lease, image) { rt.exit(1) }

		job := render.Job{version=render.VERSION, extent={7,5}, count=2}
		job.id = {scene=1, revision=1}
		job.layers[0] = {{0,0,4,3},0,0,0}
		job.layers[1] = {{3,2,4,3},12,0,0}
		a, b: [35]protocol.RGB
		pair, ready := render.start_output(1, job.extent, a[:], b[:])
		if !ready { rt.exit(1) }
		// Keep one controller read grant across all workers so the source
		// cannot return to a writer between the failed frame and its retry.
		retained := rt.invoke(abi.PROBE_MAP, abi.FACTORY, src, abi.R)
		if !protocol.accept_frame(&source.lease, image, []int{retained}) { rt.exit(1) }
		for mode, step in ([3]Probe_Mode{.Render, .Render_Fault, .Render}) {
			if step > 0 {
				job.id.revision = 2
				job.layers[1].area = {2,1,4,3}
			}
			run_render(elf, &job, []Render_Input{{&source,0,24}}, &output, 1, mode)
			id := job.id.output
			if mode == .Render_Fault {
				// Two new rows and the old third row coexist in the abandoned
				// backing. The confirmed output must still be entirely old.
				inspect := rt.invoke(abi.PROBE_MAP, abi.FACTORY, dst, abi.R)
				partial := cast(^Render_Page)uintptr(RENDER_DST)
				if inspect <= 0 || partial[0] != {1,0,0} || partial[9] != {13,0,0} ||
				   partial[17] != {13,0,0} || rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, dst, inspect) != 0 { rt.exit(1) }
				check_output_pixels(pair.front, false)
				continue
			}
			reader := rt.invoke(abi.PROBE_MAP, abi.FACTORY, dst, abi.R)
			if reader <= 0 || !protocol.accept_frame(&output.lease, id, []int{reader}) { rt.exit(1) }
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
			   !protocol.finish_frame_read(&output.lease, id, reader) ||
			   !protocol.collect_frame_release(&output.lease, id) { rt.exit(1) }
			// Releasing the renderer's loan must not publish the staged image.
			if step > 0 { check_output_pixels(pair.front, false) }
			if !render.finish_output(&pair, ticket, true) { rt.exit(1) }
			check_output_pixels(pair.front, step > 0)
		}
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, retained) != 0 ||
		   !protocol.finish_frame_read(&source.lease, image, retained) || !protocol.collect_frame_release(&source.lease, image) ||
		   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, src) != 0 ||
		   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, dst) != 0 { rt.exit(1) }
	}
}
