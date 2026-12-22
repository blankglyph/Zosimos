package init

import "os:abi"
import rt "os:native"

when #config(ORIGIN_TEST, false) {
	// Test image only. Never wait for a resolver in the normal init loop.
	// No factory, device or console rights cross this boundary.
	origin_probe :: proc "contextless" () -> string {
		start := rt.startup()
		if start.data_len != size_of(abi.PCI_View) { return "origin invalid view\r\n" }
		view := cast(^abi.PCI_View)&start.data[0]
		if view.version != abi.PCI_VIEW_VERSION { return "origin incompatible view\r\n" }
		sample := abi.Origin_Sample{origin=view.origin}
		copy(sample.slots[:], view.slots[5:8])
		data := (cast(^[size_of(sample)]u8)&sample)[:]
		access: int
		child := spawn({key="boot-origin", label="boot-origin"}, data, .App, 0, access=&access)
		if child <= 0 { return "origin spawn failed\r\n" }
		defer rt.close(access)
		wait := rt.invoke(abi.SYS_MAKE_WAIT, child)
		if wait <= 0 {
			rt.invoke(abi.SYS_TERMINATE, access)
			rt.close(child)
			return "origin wait failed\r\n"
		}
		events, rc := rt.wait_events([]int{wait}, 100)
		if rc != 0 || events.expired || !rt.is_ready(&events, wait) {
			rt.invoke(abi.SYS_TERMINATE, access)
			rt.close(wait)
			return "origin timeout\r\n"
		}
		result, status := rt.wait(wait)
		if status != 0 || result.kind != .Exited { return "origin failed\r\n" }
		if result.exit_code > 0 {
			for f, i in sample.slots {
				if int(f.lifetime) == result.exit_code {
					labels := [3]string{"origin slot 5\r\n", "origin slot 6\r\n", "origin slot 7\r\n"}
					return labels[i]
				}
			}
		}
		switch result.exit_code {
		case -100-int(abi.Origin_Status.Missing): return "origin missing\r\n"
		case -100-int(abi.Origin_Status.Malformed): return "origin malformed\r\n"
		case -100-int(abi.Origin_Status.Oversized): return "origin oversized\r\n"
		case -100-int(abi.Origin_Status.Unsupported): return "origin unsupported\r\n"
		case -100-int(abi.Origin_Status.Conflict): return "origin conflict\r\n"
		}
		return "origin rejected\r\n"
	}
}
