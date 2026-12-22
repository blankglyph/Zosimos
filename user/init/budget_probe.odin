package init

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"
import "os:render"

when abi.OBJECT_TEST {
	// The diagnostic factory serializes creation. No allocation is visible
	// to a client until the entire set exists. Production needs an equally
	// strong reservation across all services sharing the object store.
	allocate_set :: proc "contextless" (b: render.Buffer_Budget, accounts: []render.Buffer_Account,
	                                    owner: u64, pages: []int, class := render.Buffer_Class.Ordinary,
	                                    rolled_back: ^int = nil) -> int {
		if len(pages) > abi.PROBE_SLOTS || !render.can_allocate(b, accounts, owner, pages, class) { return abi.NO_SPACE }
		fresh: [abi.PROBE_SLOTS]int
		for n, i in pages {
			id := build_object(abi.PROBE_CREATE, abi.FACTORY, n)
			if id <= 0 {
				for pending in fresh[:i] {
					if rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, pending) != 0 { rt.exit(1) }
				}
				if rolled_back != nil { rolled_back^ = i }
				return id
			}
			fresh[i] = id
		}
		at := 0
		for &a in accounts {
			if a.object != 0 { continue }
			a = {owner=owner, object=fresh[at], pages=pages[at]}
			at += 1
			if at == len(pages) { return 0 }
		}
		rt.exit(1)
	}

	retire_buffer :: proc "contextless" (a: ^render.Buffer_Account) -> bool {
		if a.object <= 0 || a.lease.phase != .Free ||
		   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, a.object) != 0 { return false }
		a^ = {}
		return true
	}

	// The initial allocations occupy consecutive slots in an empty store.
	hold_image :: proc "contextless" (a: ^render.Buffer_Account, slot: int, marker: u8) -> ^u8 {
		pixel := cast(^u8)uintptr(abi.PROBE_BASE+slot*abi.PROBE_STRIDE)
		writer := rt.invoke(abi.PROBE_MAP, abi.FACTORY, a.object, abi.R|abi.W)
		id, ok := protocol.begin_frame_write(&a.lease, 1, u64(a.object))
		if writer <= 0 || !ok { rt.exit(1) }
		intrinsics.volatile_store(pixel, marker)
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, a.object, writer) != 0 ||
		   !protocol.submit_frame(&a.lease, id) { rt.exit(1) }
		reader := rt.invoke(abi.PROBE_MAP, abi.FACTORY, a.object, abi.R)
		if !protocol.accept_frame(&a.lease, id, []int{reader}) { rt.exit(1) }
		return pixel
	}

	release_image :: proc "contextless" (a: ^render.Buffer_Account) {
		id, reader := a.lease.id, a.lease.readers[0]
		if rt.invoke(abi.PROBE_WITHDRAW, abi.FACTORY, a.object, reader) != 0 ||
		   !protocol.finish_frame_read(&a.lease, id, reader) ||
		   !protocol.collect_frame_release(&a.lease, id) { rt.exit(1) }
	}

	// Two terminal pairs, a resizing app and a renderer with an old output
	// still held. Four bytes per pixel is a stress case, not a wire format.
	check_buffer_budget :: proc "contextless" (elf: ^abi.Image) {
		terminal :: (protocol.WINDOW_PIXELS*4+abi.PAGE-1)/abi.PAGE
		app :: 1280*720*4/abi.PAGE
		full :: 1920*1080*4/abi.PAGE
		replacement := render.buffer_frames(full)
		steady := 4*render.buffer_frames(terminal)+2*render.buffer_frames(app)+replacement
		peak := steady+3*replacement
		budget := render.Buffer_Budget{
			session={10,peak}, client={4,2*(render.buffer_frames(app)+replacement)},
			reserve={1,replacement}, max_pages=abi.PROBE_STRIDE/abi.PAGE,
		}
		ledger: [abi.PROBE_SLOTS]render.Buffer_Account
		before := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
		if allocate_set(budget, ledger[:], 1, []int{full}) != 0 ||
		   allocate_set(budget, ledger[:], 2, []int{terminal,terminal}) != 0 ||
		   allocate_set(budget, ledger[:], 3, []int{terminal,terminal}) != 0 ||
		   allocate_set(budget, ledger[:], 4, []int{app,app}) != 0 ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before-steady { rt.exit(1) }

		// Reuse the same output across frames. Keep both the last output
		// and the application's old image readable throughout the resize.
		old := &ledger[0]
		for i in 1..=2 {
			if intrinsics.volatile_load(hold_image(old, 0, u8(i))) != u8(i) { rt.exit(1) }
			release_image(old)
		}
		pixel := hold_image(old, 0, 3)
		content := hold_image(&ledger[5], 5, 42)
		if rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before-steady { rt.exit(1) }

		// Outside pressure leaves one free slot. The first new buffer fits
		// and the second fails. Check both accounting and physical rollback.
		pressure: [abi.PROBE_SLOTS-8]int
		for &id in pressure {
			id = build_object(abi.PROBE_CREATE, abi.FACTORY, 1)
			if id <= 0 { rt.exit(1) }
		}
		resize := []int{full,full}
		saved := ledger
		remaining := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
		rolled_back: int
		if allocate_set(budget, ledger[:], 4, resize, rolled_back=&rolled_back) != abi.NO_SPACE ||
		   rolled_back != 1 || ledger != saved || intrinsics.volatile_load(content) != 42 ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != remaining { rt.exit(1) }
		for id in pressure {
			if rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, id) != 0 { rt.exit(1) }
		}

		if allocate_set(budget, ledger[:], 4, resize) != 0 ||
		   allocate_set(budget, ledger[:], 5, []int{1}) != abi.NO_SPACE ||
		   allocate_set(budget, ledger[:], 1, []int{full}, .Recovery) != 0 ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before-peak ||
		   retire_buffer(old) || intrinsics.volatile_load(pixel) != 3 ||
		   intrinsics.volatile_load(content) != 42 { rt.exit(1) }
		check_direct_render(elf, ledger[:])
		if intrinsics.volatile_load(pixel) != 3 || intrinsics.volatile_load(content) != 42 ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before-peak { rt.exit(1) }
		release_image(old)
		release_image(&ledger[5])
		for &a in ledger {
			if a.object != 0 && !retire_buffer(&a) { rt.exit(1) }
		}
		if rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before { rt.exit(1) }
	}
}
