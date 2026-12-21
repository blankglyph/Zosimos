package init

import "os:abi"
import "os:catalog"
import "os:image"
import "os:protocol"
import rt "os:native"

when #config(SCHEDULER_TEST, false) {
	// Only this diagnostic factory supplies a private region to the fault
	// fixture. Launching the same executable through the catalog gets none.
	exercise_private_launch :: proc "contextless" (index: catalog.Index) {
		entry, found := catalog.lookup(index, "fault")
		if !found { rt.exit(1) }
		base, size := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)entry.key)
		elf: abi.Image
		if !image.parse(base, size, abi.USER_BASE, abi.IMAGE_LIMIT, &elf) { rt.exit(1) }
		pages := int(protocol.GRID_PAGES)
		cost := abi.LAUNCH_FRAMES + pages + abi.private_tables(pages)
		for s in elf.segments[:elf.count] { cost += int((s.memory_size+abi.PAGE-1)/abi.PAGE) }
		baseline := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
		for mode in ([5]string{"abort", "fill", "nx", "end", "fill"}) {
			child := rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, 97, cost)
			if child <= 0 || load(child, &elf) != 0 ||
			   rt.invoke(abi.SYS_MAP, child, abi.PRIVATE_BASE, abi.R|abi.W) != abi.INVALID { rt.exit(1) }
			start := cast(^abi.Startup)uintptr(abi.BUFFER)
			start^ = {version=abi.VERSION, private_pages=max(u64)}
			n, ok := protocol.encode_launch(start.data[:], "fault", []string{mode})
			if !ok { rt.exit(1) }
			start.data_len = u64(n)
			before := rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
			if rt.invoke(abi.SYS_START, child, int(elf.entry), 0, -1) != abi.INVALID ||
			   rt.invoke(abi.SYS_START, child, int(elf.entry), 0, pages+1) != abi.NO_SPACE ||
			   rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != before { rt.exit(1) }
			if mode == "abort" {
				if rt.invoke(abi.SYS_ABORT, child) != 0 { rt.exit(1) }
			} else {
				if rt.invoke(abi.SYS_START, child, int(elf.entry), 0, pages) != 0 ||
				   rt.invoke(abi.SYS_START, child, int(elf.entry), 0, pages) != abi.DENIED { rt.exit(1) }
				result, rc := rt.wait(rt.invoke(abi.SYS_MAKE_WAIT, child))
				if rc != 0 { rt.exit(1) }
				if mode == "fill" {
					if result.kind != .Exited || result.exit_code != 0 { rt.exit(1) }
				} else {
					address := u64(abi.PRIVATE_BASE)
					if mode == "end" { address += u64(pages)*abi.PAGE }
					error := u64(21) if mode == "nx" else u64(6)
					if result.kind != .Faulted || result.fault.vector != abi.PAGE_FAULT ||
					   result.fault.address != address || result.fault.error_code != error { rt.exit(1) }
				}
			}
			if rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline { rt.exit(1) }
		}
		retire(97)
	}
}
