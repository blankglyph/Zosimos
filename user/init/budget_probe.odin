package init

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"
import "os:render"

when abi.OBJECT_TEST {
	// One factory serializes the test. Hold every object and frame before
	// preparing any pages. The optional view has a separate lifetime.
	allocate_set :: proc "contextless" (c: ^render.Capacity, accounts: []render.Buffer_Account,
	                                    owner: u64, pages: []int, class := render.Capacity_Class.Ordinary,
	                                    rolled_back: ^int = nil, view: ^render.Receipt = nil) -> int {
		fresh: [abi.PROBE_SLOTS]int
		costs: [abi.PROBE_SLOTS+1]render.Resources
		held: [len(costs)]render.Receipt
		count := len(pages)
		if count > len(fresh) || !render.buffer_costs(pages,abi.PROBE_STRIDE/abi.PAGE,costs[:count]) { return abi.INVALID }
		if view != nil {
			if view^ != {} { return abi.BUSY }
			costs[count] = #partial render.Resources{.Windows=1,.Routes=1}
			count += 1
		}
		free := 0
		for &a in accounts { if a.object == 0 { free += 1 } }
		if free < len(pages) || render.reserve_capacity(c,owner,class,costs[:count],held[:count]) != {} {
			return abi.NO_SPACE
		}
		// A failed reservation or preparation must refund both layers.
		reserved, prepared := 0, 0
		committed := false
		defer {
			if !committed {
				for id, i in fresh[:reserved] {
					op := abi.PROBE_DESTROY if i < prepared else abi.PROBE_CANCEL
					if rt.invoke(op,abi.FACTORY,id) != 0 { rt.exit(1) }
				}
				for receipt in held[:count] { if !render.release_capacity(c,receipt) { rt.exit(1) } }
				if rolled_back != nil { rolled_back^ = reserved }
			}
		}
		free_frames := rt.invoke(abi.SYS_STATS,abi.FRAME_STATS)
		available := rt.invoke(abi.SYS_STATS,abi.FACTORY)
		for n, i in pages {
			id := rt.invoke(abi.PROBE_CREATE,abi.FACTORY,n)
			// Reservations consume credit only. Even a failing last ticket
			// must leave every physical frame untouched.
			if id > 0 { available -= costs[i][.Frames] }
			if rt.invoke(abi.SYS_STATS,abi.FRAME_STATS) != free_frames ||
			   rt.invoke(abi.SYS_STATS,abi.FACTORY) != available { rt.exit(1) }
			if id <= 0 { return id }
			fresh[i] = id
			reserved += 1
		}
		for n, i in pages {
			for {
				rc := rt.invoke(abi.PROBE_CREATE,abi.FACTORY,n,fresh[i])
				if rc == 0 { break }
				if rc != abi.WOULD_BLOCK { return rc }
			}
			prepared += 1
		}
		at := 0
		for &a in accounts {
			if a.object != 0 { continue }
			a = {charge=held[at], object=fresh[at], pages=pages[at]}
			at += 1
			if at == len(pages) { break }
		}
		if view != nil { view^ = held[len(pages)] }
		committed = true
		return 0
	}

	retire_buffer :: proc "contextless" (c: ^render.Capacity, a: ^render.Buffer_Account) -> bool {
		if a.object <= 0 || a.lease.phase != .Free ||
		   rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, a.object) != 0 { return false }
		if !render.release_capacity(c,a.charge) { rt.exit(1) }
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
		restore := 2*render.buffer_frames(terminal)
		// The views, routes and control request are model charges. Only
		// the images below use the kernel store. Include a receipt slot
		// for each image and view plus the independent control operation.
		charges: [abi.PROBE_SLOTS+4+1]render.Charge
		budget := render.Capacity{charges=charges[:], limits={
			session = #partial render.Resources{.Records=len(charges),.Windows=4,.Routes=4,.Objects=abi.PROBE_SLOTS,.Frames=peak+restore,.Requests=1},
			client = #partial render.Resources{.Records=5,.Windows=2,.Routes=2,.Objects=4,.Frames=2*(render.buffer_frames(app)+replacement)},
			control = #partial render.Resources{.Records=1,.Requests=1},
			restore = #partial render.Resources{.Records=3,.Windows=1,.Routes=1,.Objects=2,.Frames=restore},
			recovery = #partial render.Resources{.Records=1,.Objects=1,.Frames=replacement},
		}}
		views: [4]render.Receipt
		ledger: [abi.PROBE_SLOTS]render.Buffer_Account
		before := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
		credit := rt.invoke(abi.SYS_STATS, abi.FACTORY)
		if allocate_set(&budget, ledger[:], 1, []int{full}) != 0 ||
		   allocate_set(&budget, ledger[:], 2, []int{terminal,terminal},view=&views[0]) != 0 ||
		   allocate_set(&budget, ledger[:], 3, []int{terminal,terminal},view=&views[1]) != 0 ||
		   allocate_set(&budget, ledger[:], 4, []int{app,app},view=&views[2]) != 0 ||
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
		saved, prior := ledger, charges
		available := rt.invoke(abi.SYS_STATS, abi.FACTORY)
		remaining := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
		rolled_back: int
		if allocate_set(&budget, ledger[:], 4, resize, rolled_back=&rolled_back) != abi.NO_SPACE ||
		   rolled_back != 1 || ledger != saved || charges != prior ||
		   rt.invoke(abi.SYS_STATS, abi.FACTORY) != available || intrinsics.volatile_load(content) != 42 ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != remaining { rt.exit(1) }
		for id in pressure {
			if rt.invoke(abi.PROBE_DESTROY, abi.FACTORY, id) != 0 { rt.exit(1) }
		}

		if allocate_set(&budget, ledger[:], 4, resize) != 0 ||
		   allocate_set(&budget, ledger[:], 5, []int{1}) != abi.NO_SPACE ||
		   allocate_set(&budget, ledger[:], 1, []int{full}, .Recovery) != 0 ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before-peak ||
		   retire_buffer(&budget,old) || intrinsics.volatile_load(pixel) != 3 ||
		   intrinsics.volatile_load(content) != 42 { rt.exit(1) }
		// With optional storage exhausted, admit a replacement terminal
		// view while the renderer recovers and both old reads stay live.
		pair := []int{terminal,terminal}
		if allocate_set(&budget,ledger[:],5,pair,view=&views[3]) != abi.NO_SPACE || views[3] != {} ||
		   allocate_set(&budget,ledger[:],2,pair,.Restore,view=&views[3]) != 0 ||
		   rt.invoke(abi.SYS_STATS,abi.FRAME_STATS) != before-peak-restore { rt.exit(1) }
		control: [1]render.Receipt
		if render.reserve_capacity(&budget,1,.Control,[]render.Resources{#partial render.Resources{.Requests=1}},control[:]) != {} ||
		   rt.invoke(abi.PROBE_CREATE,abi.FACTORY,1) != abi.NO_SPACE { rt.exit(1) }
		check_direct_render(elf, ledger[:])
		if !render.release_capacity(&budget,control[0]) || !render.release_capacity(&budget,views[3]) ||
		   !retire_buffer(&budget,&ledger[10]) || !retire_buffer(&budget,&ledger[11]) { rt.exit(1) }
		if intrinsics.volatile_load(pixel) != 3 || intrinsics.volatile_load(content) != 42 ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before-peak { rt.exit(1) }
		release_image(old)
		release_image(&ledger[5])
		for &a in ledger {
			if a.object != 0 && !retire_buffer(&budget,&a) { rt.exit(1) }
		}
		for v in views[:3] { if !render.release_capacity(&budget,v) { rt.exit(1) } }
		if charges != {} || rt.invoke(abi.SYS_STATS, abi.FACTORY) != credit ||
		   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before { rt.exit(1) }
	}
}
