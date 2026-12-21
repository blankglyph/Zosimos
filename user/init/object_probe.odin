package init

import "base:intrinsics"
import "os:abi"
import "os:image"
import rt "os:native"

when abi.OBJECT_TEST {
	// One page into a second leaf, so both ends exercise real permissions.
	PROBE_PAGES :: abi.LEAF_PAGES+1
	PROBE_BYTES :: PROBE_PAGES*abi.PAGE
	PROBE_SYNC :: 2
	Probe_Mode :: enum u8 { Write, Read, Revoke, Execute, End, Absent, Producer, Reader, Abandon, Render, Render_Fault }

	// The only user image in this fixture is the diagnostic init. Its
	// children run the same code without any factory or statistics grant.
	object_child :: proc "contextless" () -> ! {
		mode := Probe_Mode(rt.startup().data[0])
		if rt.invoke(abi.PROBE_CREATE, abi.FACTORY, 1) != abi.DENIED { rt.exit(1) }
		if mode == .Render || mode == .Render_Fault { render_child(mode) }
		if mode == .Producer || mode == .Reader || mode == .Abandon { frame_child(mode) }
		first := cast(^u8)uintptr(abi.PROBE_BASE)
		last := cast(^u8)uintptr(abi.PROBE_BASE+PROBE_BYTES-1)
		if mode == .Write || mode == .Revoke {
			intrinsics.volatile_store(first, u8(0xc3))
			intrinsics.volatile_store(last, u8(77))
			if mode == .Write { rt.exit(0) }
			if rt.request(PROBE_SYNC, 1, "") != 0 { rt.exit(1) }
			// A withdrawn writer must fault even after warming its TLB.
			intrinsics.volatile_store(last, u8(78))
			rt.exit(1)
		}
		if intrinsics.volatile_load(first) != 0xc3 || intrinsics.volatile_load(last) != 77 { rt.exit(1) }
		if mode == .Read { intrinsics.volatile_store(last, u8(78)) }
		if mode == .End { intrinsics.volatile_store(cast(^u8)uintptr(abi.PROBE_BASE+PROBE_BYTES), u8(1)) }
		if mode == .Execute {
			run := cast(proc "c" ())rawptr(first)
			run()
		}
		rt.exit(1)
	}

	check_mapping :: proc "contextless" (elf: ^abi.Image, id: int, mode: Probe_Mode, address, error: u64) {
		before := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
		child := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
		if child <= 0 || load(child, elf) != 0 { rt.exit(1) }
		grant := 0
		if mode != .Absent {
			rights := abi.R|abi.W if mode == .Write || mode == .Revoke else abi.R
			grant = rt.invoke(abi.PROBE_MAP, child, id, rights)
			if grant <= 0 || rt.invoke(abi.PROBE_MAP, abi.FACTORY, id, abi.R|abi.W) != abi.BUSY { rt.exit(1) }
		}
		if mode == .Revoke && rt.invoke(abi.SYS_GRANT, child, PROBE_SYNC, abi.SELF, 1) != 0 { rt.exit(1) }
		start := cast(^abi.Startup)uintptr(abi.BUFFER)
		start^ = {version=abi.VERSION, data_len=1}
		start.data[0] = u8(mode)
		if rt.invoke(abi.SYS_START, child, int(elf.entry)) != 0 { rt.exit(1) }
		if mode == .Revoke {
			if rt.receive().op != 1 || rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, id, grant) != 0 { rt.exit(1) }
			rt.reply(0)
		}
		result, rc := rt.wait(rt.invoke(abi.SYS_MAKE_WAIT, child))
		if rc != 0 || rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before ||
		   rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, id, grant) != abi.CLOSED { rt.exit(1) }
		if mode == .Write {
			if result.kind != .Exited || result.exit_code != 0 { rt.exit(1) }
		} else if result.kind != .Faulted || result.fault.vector != abi.PAGE_FAULT ||
		          result.fault.address != address || result.fault.error_code != error { rt.exit(1) }
	}

	// Fill the store. Changing one allocation must leave the others intact.
	check_object_slots :: proc "contextless" () {
		ids: [abi.PROBE_SLOTS]int
		for &id, i in ids {
			pages := abi.PROBE_STRIDE/abi.PAGE if i == 0 else 1
			id = rt.invoke(abi.PROBE_CREATE, abi.FACTORY, pages)
			if id <= 0 || rt.invoke(abi.PROBE_MAP, abi.FACTORY, id, abi.R|abi.W) <= 0 { rt.exit(1) }
			at := cast(^u8)uintptr(abi.PROBE_BASE+i*abi.PROBE_STRIDE)
			if intrinsics.volatile_load(at) != 0 { rt.exit(1) }
			intrinsics.volatile_store(at, u8(i+1))
		}
		if rt.invoke(abi.PROBE_CREATE, abi.FACTORY, 1) != abi.NO_SPACE { rt.exit(1) }
		intrinsics.volatile_store(cast(^u8)uintptr(abi.PROBE_BASE+abi.PROBE_STRIDE-1), u8(99))
		for id, i in ids {
			at := cast(^u8)uintptr(abi.PROBE_BASE+i*abi.PROBE_STRIDE)
			if intrinsics.volatile_load(at) != u8(i+1) ||
			   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, id) != 0 { rt.exit(1) }
		}
	}

	exercise_memory_objects :: proc "contextless" () -> ! {
		if rt.startup().bundle_size == 0 { object_child() }
		base, size := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)string("init"))
		elf: abi.Image
		if !image.parse(base, size, abi.USER_BASE, abi.IMAGE_LIMIT, &elf) { rt.exit(1) }
		baseline := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
		cost := PROBE_PAGES+abi.private_tables(PROBE_PAGES)
		// Check exact admission and refund when the owner never starts.
		for _ in 0..<2 {
			owner := rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, 97, abi.SPACE_TABLES+cost)
			if owner <= 0 || rt.invoke(abi.PROBE_CREATE, owner, PROBE_PAGES+1) != abi.NO_SPACE ||
			   rt.invoke(abi.PROBE_CREATE, owner, PROBE_PAGES) <= 0 ||
			   rt.invoke(abi.PROBE_CREATE, owner, 1) != abi.NO_SPACE ||
			   rt.invoke(abi.SYS_ABORT, owner) != 0 ||
			   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline { rt.exit(1) }
		}
		retire(97)
		check_object_slots()
		check_buffer_budget()
		check_frame_handoff(&elf)
		check_render_recovery(&elf)
		if rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline { rt.exit(1) }
		id := rt.invoke(abi.PROBE_CREATE, abi.FACTORY, PROBE_PAGES)
		if id <= 0 || rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline-cost { rt.exit(1) }
		last :: abi.PROBE_BASE+PROBE_BYTES-1
		check_mapping(&elf, id, .Write, 0, 0)
		check_mapping(&elf, id, .Absent, abi.PROBE_BASE, 4)
		check_mapping(&elf, id, .Revoke, last, 6)
		grant := rt.invoke(abi.PROBE_MAP, abi.FACTORY, id, abi.R)
		if grant <= 0 || rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline-cost { rt.exit(1) }
		check_mapping(&elf, id, .Read, last, 7)
		check_mapping(&elf, id, .Execute, abi.PROBE_BASE, 21)
		check_mapping(&elf, id, .End, last+1, 6)
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, id, grant) != 0 { rt.exit(1) }
		writer := rt.invoke(abi.PROBE_MAP, abi.FACTORY, id, abi.R|abi.W)
		if writer <= 0 || rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, id, grant) != abi.CLOSED { rt.exit(1) }
		bytes := cast(^[PROBE_BYTES]u8)uintptr(abi.PROBE_BASE)
		for &b in bytes[:] { b = 0xaa }
		if rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, id) != 0 { rt.exit(1) }
		next := rt.invoke(abi.PROBE_CREATE, abi.FACTORY, PROBE_PAGES)
		if next <= 0 || rt.invoke(abi.PROBE_MAP, abi.FACTORY, id, abi.R) != abi.DENIED ||
		   rt.invoke(abi.PROBE_MAP, abi.FACTORY, next, abi.R) <= 0 { rt.exit(1) }
		for &b in bytes[:] { if intrinsics.volatile_load(&b) != 0 { rt.exit(1) } }
		if rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, next) != 0 ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline { rt.exit(1) }
		rt.invoke(abi.PROBE_DONE, abi.FACTORY)
		rt.exit(1)
	}
}
