package init

import "base:intrinsics"
import "os:abi"
import "os:image"
import "os:protocol"
import rt "os:native"

when abi.OBJECT_TEST {
	// One page into a second leaf, so both ends exercise real permissions.
	PROBE_PAGES :: abi.LEAF_PAGES+1
	PROBE_BYTES :: PROBE_PAGES*abi.PAGE
	PROBE_SYNC :: 2
	Probe_Mode :: enum u8 { Write, Read, Revoke, Execute, End, Absent, Producer, Reader, Abandon, Render, Render_Fault, Private, Private_End, Private_NX }

	// The only user image in this fixture is the diagnostic init. Its
	// children run the same code without any factory or statistics grant.
	object_child :: proc "contextless" () -> ! {
		mode := Probe_Mode(rt.startup().data[0])
		if build_object(abi.PROBE_CREATE, abi.FACTORY, 1) != abi.DENIED { rt.exit(1) }
		if mode == .Private || mode == .Private_End || mode == .Private_NX {
			if rt.startup().private_pages != protocol.CLIENT_PAGES ||
			   rt.invoke(abi.PRIVATE_INIT, abi.FACTORY, 1) != abi.DENIED { rt.exit(1) }
			body := cast(^[protocol.CLIENT_BYTES]u8)uintptr(abi.PRIVATE_BASE)
			for &b in body[:] {
				if intrinsics.volatile_load(&b) != 0 { rt.exit(1) }
				b = 0xad
			}
			if mode == .Private_NX {
				intrinsics.volatile_store(&body[0],u8(0xc3))
				run := cast(proc "c" ())rawptr(body)
				run()
				rt.exit(1)
			}
			if mode == .Private_End {
				intrinsics.volatile_store(cast(^u8)uintptr(abi.PRIVATE_BASE+protocol.CLIENT_BYTES), u8(1))
				rt.exit(1)
			}
			rt.exit(0)
		}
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
			id = build_object(abi.PROBE_CREATE, abi.FACTORY, pages)
			if id <= 0 || rt.invoke(abi.PROBE_MAP, abi.FACTORY, id, abi.R|abi.W) <= 0 { rt.exit(1) }
			at := cast(^u8)uintptr(abi.PROBE_BASE+i*abi.PROBE_STRIDE)
			if intrinsics.volatile_load(at) != 0 { rt.exit(1) }
			intrinsics.volatile_store(at, u8(i+1))
		}
		if build_object(abi.PROBE_CREATE, abi.FACTORY, 1) != abi.NO_SPACE { rt.exit(1) }
		intrinsics.volatile_store(cast(^u8)uintptr(abi.PROBE_BASE+abi.PROBE_STRIDE-1), u8(99))
		for id, i in ids {
			at := cast(^u8)uintptr(abi.PROBE_BASE+i*abi.PROBE_STRIDE)
			if intrinsics.volatile_load(at) != u8(i+1) ||
			   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, id) != 0 { rt.exit(1) }
		}
	}

	// Check physical consumption separately from the full admission charge.
	// Cancel before any work, during a leaf and after crossing into the next.
	check_object_preparation :: proc "contextless" () {
		pages :: 2*abi.LEAF_PAGES
		cost :: pages+2
		free := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
		available := rt.invoke(abi.SYS_STATS, abi.FACTORY)
		for threshold in ([3]int{0, 1, abi.LEAF_PAGES+2}) {
			id := rt.invoke(abi.PROBE_CREATE, abi.FACTORY, pages)
			if id <= 0 || rt.invoke(abi.SYS_STATS, abi.FACTORY) != available-cost ||
			   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != free { rt.exit(1) }
			used := 0
			for used < threshold {
				if rt.invoke(abi.PROBE_CREATE, abi.FACTORY, pages, id) != abi.WOULD_BLOCK { rt.exit(1) }
				next := free-rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
				if next <= used || next-used > 65 || rt.invoke(abi.SYS_STATS, abi.FACTORY) != available-cost { rt.exit(1) }
				used = next
			}
			if rt.invoke(abi.PROBE_MAP, abi.FACTORY, id, abi.R) != abi.DENIED ||
			   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, id) != abi.DENIED ||
			   rt.invoke(abi.PROBE_CREATE, abi.FACTORY, pages-1, id) != abi.DENIED ||
			   rt.invoke(abi.PROBE_CANCEL, abi.FACTORY, id) != 0 ||
			   rt.invoke(abi.PROBE_CANCEL, abi.FACTORY, id) != abi.DENIED ||
			   rt.invoke(abi.PROBE_CREATE, abi.FACTORY, pages, id) != abi.DENIED ||
			   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != free ||
			   rt.invoke(abi.SYS_STATS, abi.FACTORY) != available { rt.exit(1) }
		}
		// Abort the unstarted owner with a live ticket. Reuse its exact
		// reservation and task slot, then try to resume the old operation.
		owner := rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, 97, abi.SPACE_TABLES+cost)
		old := rt.invoke(abi.PROBE_CREATE, owner, pages)
		if owner <= 0 || old <= 0 || rt.invoke(abi.PROBE_CREATE, owner, 1) != abi.NO_SPACE ||
		   rt.invoke(abi.PROBE_CREATE, owner, pages, old) != abi.WOULD_BLOCK ||
		   rt.invoke(abi.PROBE_CREATE, abi.FACTORY, pages, old) != abi.DENIED ||
		   rt.invoke(abi.SYS_START, owner) != abi.BUSY ||
		   rt.invoke(abi.SYS_ABORT, owner) != 0 || rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != free { rt.exit(1) }
		fresh := rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, 97, abi.SPACE_TABLES+cost)
		if fresh <= 0 || rt.invoke(abi.PROBE_CREATE, fresh, pages, old) != abi.DENIED ||
		   build_object(abi.PROBE_CREATE, fresh, pages) <= old ||
		   rt.invoke(abi.PROBE_CANCEL, fresh, old) != abi.DENIED ||
		   rt.invoke(abi.SYS_ABORT, fresh) != 0 { rt.exit(1) }
		retire(97)
		if rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != free ||
		   rt.invoke(abi.SYS_STATS, abi.FACTORY) != available { rt.exit(1) }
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
			if owner <= 0 || build_object(abi.PROBE_CREATE, owner, PROBE_PAGES+1) != abi.NO_SPACE ||
			   build_object(abi.PROBE_CREATE, owner, PROBE_PAGES) <= 0 ||
			   build_object(abi.PROBE_CREATE, owner, 1) != abi.NO_SPACE ||
			   rt.invoke(abi.SYS_ABORT, owner) != 0 ||
			   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline { rt.exit(1) }
		}
		retire(97)
		check_object_preparation()
		check_private_image(&elf)
		check_object_slots()
		check_buffer_budget(&elf)
		check_frame_handoff(&elf)
		check_render_recovery(&elf)
		if rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline { rt.exit(1) }
		id := build_object(abi.PROBE_CREATE, abi.FACTORY, PROBE_PAGES)
		if id <= 0 || rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline-cost { rt.exit(1) }
		last :: abi.PROBE_BASE+PROBE_BYTES-1
		if rt.invoke(abi.PROBE_CANCEL, abi.FACTORY, id) != abi.DENIED ||
		   rt.invoke(abi.PROBE_CREATE, abi.FACTORY, PROBE_PAGES, id) != abi.DENIED { rt.exit(1) }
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
		next := build_object(abi.PROBE_CREATE, abi.FACTORY, PROBE_PAGES)
		if next <= 0 || rt.invoke(abi.PROBE_MAP, abi.FACTORY, id, abi.R) != abi.DENIED ||
		   rt.invoke(abi.PROBE_MAP, abi.FACTORY, next, abi.R) <= 0 { rt.exit(1) }
		for &b in bytes[:] { if intrinsics.volatile_load(&b) != 0 { rt.exit(1) } }
		if rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, next) != 0 ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline { rt.exit(1) }
		rt.invoke(abi.PROBE_DONE, abi.FACTORY)
		rt.exit(1)
	}
}

when abi.OBJECT_TEST {
	// A private ticket must coexist with the scene ticket without
	// disclosing the private suffix or consuming a second object slot.
	check_private_image :: proc "contextless" (elf: ^abi.Image) {
		pages :: protocol.CLIENT_PAGES
		scene :: protocol.CLIENT_SCENE_PAGES
		free := rt.invoke(abi.SYS_STATS,abi.FRAME_STATS)
		available := rt.invoke(abi.SYS_STATS,abi.FACTORY)
		prior := 0
		for phase in 0..<7 {
			budget := launch_frames(elf,.App,0)+scene+abi.private_tables(scene)+pages+1-int(phase == 0)
			child := rt.invoke(abi.SYS_CREATE_RESERVED,abi.FACTORY,97,budget)
			if child <= 0 || load(child,elf) != 0 || build_object(abi.PROBE_CREATE,child,scene) <= 0 { rt.exit(1) }
			if prior > 0 && rt.invoke(abi.PRIVATE_INIT,child,pages,prior) != abi.DENIED { rt.exit(1) }
			id := rt.invoke(abi.PRIVATE_INIT,child,pages)
			if phase == 0 {
				if id != abi.NO_SPACE { rt.exit(1) }
			} else {
				if id <= prior || rt.invoke(abi.PRIVATE_INIT,child,pages) != abi.BUSY ||
				   rt.invoke(abi.PRIVATE_INIT,child,pages-1,id) != abi.DENIED ||
				   rt.invoke(abi.SYS_START,child) != abi.BUSY { rt.exit(1) }
				prior = id
				for phase > 1 {
					before := rt.invoke(abi.SYS_STATS,abi.FRAME_STATS)
					rc := rt.invoke(abi.PRIVATE_INIT,child,pages,id)
					delta := before-rt.invoke(abi.SYS_STATS,abi.FRAME_STATS)
					if delta < 1 || delta > 65 { rt.exit(1) }
					if rc == 0 { break }
					if rc != abi.WOULD_BLOCK { rt.exit(1) }
					if phase == 2 { break }
				}
			}
			if phase <= 3 {
				if rt.invoke(abi.SYS_ABORT,child) != 0 { rt.exit(1) }
			} else {
				start := cast(^abi.Startup)uintptr(abi.BUFFER)
				start^ = {version=abi.VERSION,data_len=1}
				start.data[0] = u8(Probe_Mode.Private if phase == 4 else Probe_Mode.Private_End if phase == 5 else Probe_Mode.Private_NX)
				if rt.invoke(abi.SYS_START,child,int(elf.entry),0,1) != abi.BUSY ||
				   rt.invoke(abi.SYS_START,child,int(elf.entry)) != 0 { rt.exit(1) }
				result,rc := rt.wait(rt.invoke(abi.SYS_MAKE_WAIT,child))
				if rc != 0 { rt.exit(1) }
				if phase == 4 {
					if result.kind != .Exited || result.exit_code != 0 { rt.exit(1) }
				} else if phase == 6 {
					if result.kind != .Faulted || result.fault.address != abi.PRIVATE_BASE || result.fault.error_code != 21 { rt.exit(1) }
				} else if result.kind != .Faulted || result.fault.address != abi.PRIVATE_BASE+protocol.CLIENT_BYTES ||
				          result.fault.error_code != 6 { rt.exit(1) }
			}
			retire(97)
			if rt.invoke(abi.SYS_STATS,abi.FRAME_STATS) != free || rt.invoke(abi.SYS_STATS,abi.FACTORY) != available { rt.exit(1) }
		}
	}
}
