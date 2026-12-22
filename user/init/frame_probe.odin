package init

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"

when abi.OBJECT_TEST {
	Probe_Image :: [protocol.WINDOW_WIDTH*protocol.WINDOW_HEIGHT]protocol.RGB
	FRAME_PAGES :: (size_of(Probe_Image)+abi.PAGE-1)/abi.PAGE
	FRAME_CONTROL :: 0x434f4e54

	// Each child gets a separate endpoint bound to its exact mapping.
	// Only the owner has the factory. The writer cannot release itself.
	frame_child :: proc "contextless" (mode: Probe_Mode) -> ! {
		start := rt.startup()
		op: u64
		copy((cast(^[8]u8)&op)[:], start.data[1:9])
		tag := start.data[9:start.data_len]
		image := cast(^Probe_Image)uintptr(abi.PROBE_BASE)
		if mode == .Abandon {
			intrinsics.volatile_store(&image[0][0], u8(255))
			rt.exit(0)
		}
		if mode == .Producer {
			for &p, i in image[:] { p = {u8(i),u8(i>>8),u8(i>>16)} }
			control := rt.mint_endpoint(FRAME_CONTROL)
			if control <= 0 || rt.request(PROBE_SYNC, op, string(tag), control) != 0 { rt.exit(1) }
			// Deliberately try to collect once immediately after acceptance.
			if rt.request(PROBE_SYNC, op, string(tag)) != abi.WOULD_BLOCK { rt.exit(1) }
			// An unrelated control call must still make progress while
			// a reader holds this allocation.
			events, rc := rt.wait_events([]int{abi.SELF, PROBE_SYNC})
			if rc != 0 || !rt.is_ready(&events, abi.SELF) || rt.is_ready(&events, PROBE_SYNC) ||
			   rt.receive().op != FRAME_CONTROL { rt.exit(1) }
			rt.reply(0)
		}
		// The writer waits for release, the second reader waits for
		// permission to finish. Both can also receive unrelated calls.
		events, rc := rt.wait_events([]int{abi.SELF, PROBE_SYNC})
		if rc != 0 || !rt.is_ready(&events, PROBE_SYNC) { rt.exit(1) }
		if mode == .Reader {
			for p, i in image[:] {
				if p != {u8(i),u8(i>>8),u8(i>>16)} { rt.exit(1) }
			}
			// Die holding the last source grant.
			intrinsics.volatile_store(&image[0][0], u8(1))
			rt.exit(1)
		}
		if rt.request(PROBE_SYNC, op, string(tag)) != 0 { rt.exit(1) }
		rt.exit(0)
	}

	frame_peer :: proc "contextless" (elf: ^abi.Image, object, rights: int) -> (int, int) {
		child := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
		if child <= 0 || load(child, elf) != 0 { rt.exit(1) }
		grant := rt.invoke(abi.PROBE_MAP, child, object, rights)
		if grant <= 0 || rt.grant_endpoint(child, PROBE_SYNC, abi.SELF, u64(grant)) != 0 { rt.exit(1) }
		return child, grant
	}

	start_frame_peer :: proc "contextless" (elf: ^abi.Image, child, grant: int, mode: Probe_Mode, id: protocol.Frame_Id) -> int {
		start := cast(^abi.Startup)uintptr(abi.BUFFER)
		start^ = {version=abi.VERSION, data_len=9+size_of(id)}
		start.data[0] = u8(mode)
		op := transmute([8]u8)grant
		tag := transmute([size_of(id)]u8)id
		copy(start.data[1:9], op[:])
		copy(start.data[9:], tag[:])
		if rt.invoke(abi.SYS_START, child, int(elf.entry)) != 0 { rt.exit(1) }
		wait := rt.invoke(abi.SYS_MAKE_WAIT, child)
		if wait <= 0 { rt.exit(1) }
		return wait
	}

	frame_request :: proc "contextless" (id: protocol.Frame_Id) {
		m := rt.receive()
		tag := transmute([size_of(id)]u8)id
		if m.op != id.generation || m.length != len(tag) || string(m.bytes[:m.length]) != string(tag[:]) {
			rt.exit(1)
		}
	}

	// The producer exits after its first pixel. A second attempt seals
	// a complete image but cannot install all of the requested grants.
	check_aborted_handoffs :: proc "contextless" (elf: ^abi.Image, src: int, source: ^protocol.Frame_Lease) {
		child, writer := frame_peer(elf, src, abi.R|abi.W)
		id, ok := protocol.begin_frame_write(source, u64(writer), u64(src))
		if !ok { rt.exit(1) }
		ended, rc := rt.wait(start_frame_peer(elf, child, writer, .Abandon, id))
		if rc != 0 || ended.kind != .Exited || ended.exit_code != 0 ||
		   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, writer) != abi.CLOSED ||
		   !protocol.discard_frame(source, id) || !protocol.collect_frame_release(source, id) { rt.exit(1) }

		write := rt.invoke(abi.PROBE_MAP, abi.FACTORY, src, abi.R|abi.W)
		next, fresh := protocol.begin_frame_write(source, u64(write), u64(src))
		if write <= 0 || !fresh || protocol.submit_frame(source, id) { rt.exit(1) }
		pixels := cast(^Probe_Image)uintptr(abi.PROBE_BASE)
		for &p in pixels[:] { p = {} }
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, write) != 0 ||
		   !protocol.submit_frame(source, next) { rt.exit(1) }
		peer, provisional := frame_peer(elf, src, abi.R)
		if rt.invoke(abi.PROBE_MAP, peer, src, abi.R) != abi.BUSY ||
		   rt.invoke(abi.SYS_ABORT, peer) != 0 ||
		   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, provisional) != abi.CLOSED ||
		   !protocol.discard_frame(source, next) || !protocol.collect_frame_release(source, next) { rt.exit(1) }
	}

	// Exercise one protected source with two readers and a separate
	// copied output. No device ownership or presentation is simulated.
	check_frame_handoff :: proc "contextless" (elf: ^abi.Image) {
		src := build_object(abi.PROBE_CREATE, abi.FACTORY, FRAME_PAGES)
		dst := build_object(abi.PROBE_CREATE, abi.FACTORY, FRAME_PAGES)
		if src <= 0 || dst <= 0 { rt.exit(1) }
		source, output: protocol.Frame_Lease
		check_aborted_handoffs(elf, src, &source)
		producer, writer := frame_peer(elf, src, abi.R|abi.W)
		a, ok := protocol.begin_frame_write(&source, u64(writer), u64(src))
		if !ok { rt.exit(1) }
		produced := start_frame_peer(elf, producer, writer, .Producer, a)
		frame_request(a)
		control := rt.accept_endpoint(FRAME_CONTROL, abi.REPLY_VALUE)
		if control <= 0 { rt.exit(1) }
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, writer) != 0 ||
		   !protocol.submit_frame(&source, a) { rt.exit(1) }
		peer, reader := frame_peer(elf, src, abi.R)
		copier := rt.invoke(abi.PROBE_MAP, abi.FACTORY, src, abi.R)
		if !protocol.accept_frame(&source, a, []int{copier,reader}) { rt.exit(1) }
		watched := start_frame_peer(elf, peer, reader, .Reader, a)
		rt.message()^ = {}
		rt.reply(0)
		frame_request(a)
		if protocol.collect_frame_release(&source, a) { rt.exit(1) }
		rt.message()^ = {}
		rt.reply(abi.WOULD_BLOCK)

		// The factory mapped the first two slots in a previously empty store.
		write := rt.invoke(abi.PROBE_MAP, abi.FACTORY, dst, abi.R|abi.W)
		b, acquired := protocol.begin_frame_write(&output, u64(write), u64(dst))
		if write <= 0 || !acquired { rt.exit(1) }
		first := cast(^Probe_Image)uintptr(abi.PROBE_BASE)
		second := cast(^Probe_Image)uintptr(abi.PROBE_BASE+abi.PROBE_STRIDE)
		copy(second[:], first[:])
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, copier) != 0 ||
		   !protocol.finish_frame_read(&source, a, copier) ||
		   protocol.collect_frame_release(&source, a) ||
		   rt.invoke(abi.PROBE_MAP, abi.FACTORY, src, abi.R|abi.W) != abi.BUSY { rt.exit(1) }
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, dst, write) != 0 ||
		   !protocol.submit_frame(&output, b) { rt.exit(1) }
		held := rt.invoke(abi.PROBE_MAP, abi.FACTORY, dst, abi.R)
		if !protocol.accept_frame(&output, b, []int{held}) { rt.exit(1) }
		if rt.request(control, FRAME_CONTROL, "") != 0 || rt.close(control) != 0 { rt.exit(1) }

		// The CPU task must have faulted and lost its actual mapping
		// before the owner can count this read as complete.
		if rt.set_ready(u64(reader), true) != 0 { rt.exit(1) }
		dead, rc := rt.wait(watched)
		if rc != 0 || dead.kind != .Faulted || dead.fault.vector != abi.PAGE_FAULT ||
		   dead.fault.address != abi.PROBE_BASE || dead.fault.error_code != 7 ||
		   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, reader) != abi.CLOSED ||
		   rt.set_ready(u64(reader), false) != 0 { rt.exit(1) }
		if !protocol.finish_frame_read(&source, a, reader) || source.phase != .Released ||
		   rt.set_ready(a.generation, true) != 0 { rt.exit(1) }
		frame_request(a)
		if !protocol.collect_frame_release(&source, a) || rt.set_ready(a.generation, false) != 0 { rt.exit(1) }
		rt.message()^ = {}
		rt.reply(0)
		done, status := rt.wait(produced)
		if status != 0 || done.kind != .Exited || done.exit_code != 0 { rt.exit(1) }

		// Reuse and overwrite the source while the output is still read
		// only. A late release cannot touch either new grant.
		fresh := rt.invoke(abi.PROBE_MAP, abi.FACTORY, src, abi.R|abi.W)
		next, reused := protocol.begin_frame_write(&source, u64(fresh), u64(src))
		if fresh <= 0 || !reused || protocol.finish_frame_read(&source, a, reader) ||
		   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, writer) != abi.CLOSED ||
		   rt.invoke(abi.PROBE_MAP, abi.FACTORY, dst, abi.R|abi.W) != abi.BUSY { rt.exit(1) }
		for &p in first[:] { p = {255,255,255} }
		for p, i in second[:] {
			if p != {u8(i),u8(i>>8),u8(i>>16)} { rt.exit(1) }
		}
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, src, fresh) != 0 ||
		   !protocol.discard_frame(&source, next) || !protocol.collect_frame_release(&source, next) ||
		   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, dst, held) != 0 ||
		   !protocol.finish_frame_read(&output, b, held) || !protocol.collect_frame_release(&output, b) ||
		   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, src) != 0 ||
		   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, dst) != 0 { rt.exit(1) }
	}
}
