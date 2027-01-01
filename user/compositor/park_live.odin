#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import "os:render"

when abi.OFFLINE_KIT {
	// All swaps happen in the writable interval. A repeated composition
	// can reuse the packed copy without decoding a hidden pane.
	hidden: [FLOATING_LIMIT]int
	occupied: [protocol.GRID_WINDOWS]int

	park_slot :: proc "contextless" (i: int) -> ^Parked_Front {
		return cast(^Parked_Front)uintptr(abi.PRIVATE_BASE+protocol.CLIENT_BYTES+i*protocol.PARK_BYTES)
	}

	unpack_parked :: proc "contextless" (i: int,s: ^Surface) {
		if hidden[i] == 0 { return }
		require(output_queue.request == 0)
		if i == CLIENT_INDEX {
			prior_body(true)
		} else {
			read_front(park_slot(i),s.pixels[:hidden[i]])
			occupied[i] = hidden[i]
		}
		hidden[i] = 0
	}

	erase_parked :: proc "contextless" (i: int) {
		hidden[i] = 0
		if i < CLIENT_INDEX && len(floating.storage) == protocol.CLIENT_PIXELS {
			for &b in (cast(^[protocol.PARK_BYTES]u8)park_slot(i))[:] { b = 0 }
		}
	}

	// Every job is a loan of whole pages. Clear the ends of old, larger
	// images, vacated slots, parked bodies, obsolete decoration and padding.
	prepare_loan :: proc "contextless" (surfaces: []Surface) {
		n := len(floating.storage)
		large := n == protocol.CLIENT_PIXELS
		end := protocol.CLIENT_SLOT if large else n
		render.compose_row([]render.Bound_Layer{},0,0,floating.storage[protocol.GRID_WINDOWS*protocol.GRID_CAPACITY:end],{})
		pages,_ := protocol.scene_span(large)
		bytes := (cast([^]u8)raw_data(floating.storage))[:pages*abi.PAGE]
		for &b in bytes[n*3:] { b = 0 }
		for i in 0..<protocol.GRID_WINDOWS {
			s := &surfaces[i]
			live := int(s.area.width*s.area.height) if s.visible else 0
			if large && live > 0 && floating.windows[i].parked {
				if hidden[i] == 0 {
					require(store_front(park_slot(i),s.pixels[:live]))
					hidden[i] = live
				}
				live = 0
			}
			region := floating.storage[i*protocol.GRID_CAPACITY:][:protocol.GRID_CAPACITY]
			// The current frame could have been written and then parked
			// or retired without having joined a previous loan.
			limit := max(occupied[i],int(s.area.width*s.area.height))
			if live < limit { for &pixel in region[live:limit] { pixel = {} } }
			occupied[i] = live
		}
		if !large { return }
		s := &surfaces[CLIENT_INDEX]
		if s.visible && floating.windows[CLIENT_INDEX].parked && hidden[CLIENT_INDEX] == 0 {
			size := client_extent(s.area)
			mirror := (cast(^[protocol.CLIENT_BYTES/3]protocol.RGB)uintptr(abi.PRIVATE_BASE))[:]
			require(render.mirror_rows(client_slot(size),mirror,size,0,int(size[1]),false))
			hidden[CLIENT_INDEX] = int(size[0]*size[1])
			clear_slot()
		}
	}
}
