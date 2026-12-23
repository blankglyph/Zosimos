package init

import "os:abi"
import "os:catalog"
import hw "os:drivers"
import rt "os:native"

when abi.OFFLINE_KIT {
	COORD_KEY :: SESSION_KEY+2
	coord: hw.Coordinator
	coord_control: int
	coord_exit: abi.Completion
	selection: hw.Selection

	start_hardware :: proc "contextless" (access: ^int = nil) -> bool {
		if !hw.start_coordinator(&coord, 3) { return false }
		start := rt.startup()
		view := cast(^abi.PCI_View)&start.data[0]
		if start.data_len != size_of(abi.PCI_View) || view.version != abi.PCI_VIEW_VERSION {
			hw.lose_coordinator(&coord, coord.session)
			return false
		}
		v := hw.Paired_View{version=hw.PAIRED_POLICY, session=coord.session, boot_address=view.boot_address,
		                    boot=view.slots[0], origin=view.origin}
		for slot, i in hw.PAIRED_ROLES {
			v.devices[i] = view.slots[slot]
			control := ([3]int{grid.display, grid.keyboard, drivers[0]})[i]
			if control <= 0 { continue }
			status := rt.invoke(abi.PCI_GRANT_STATE, control, slot, int(v.devices[i].lifetime))
			if status > 0 { v.grants[i] = abi.PCI_Grant_State(status) }
		}
		data := (cast(^[size_of(v)]u8)&v)[:]
		child := spawn({key="hwcoord", label="hwcoord"}, data, .App, 0, reserve=COORD_KEY, access=access)
		if child <= 0 { hw.lose_coordinator(&coord, coord.session); return false }
		coord_control = child
		return true
	}

	// One private, bounded selection request per start. The normal probe
	// loop keeps collecting provider exits and serving independent requests.
	// Before any attachment a failed attempt is cleanly replaceable.
	select_hardware :: proc "contextless" (index: catalog.Index) {
		for {
			stop: int
			if !start_hardware(&stop) { hardware_stopped(); return }
			h := rt.invoke(abi.SYS_CONTROL_ENDPOINT, coord_control, hw.SELECT_BOOT)
			if h > 0 {
				ok := probe(index, h, hw.SELECT_BOOT)
				rt.close(h)
				if ok && rt.message().length == size_of(hw.Selection) {
					s := (cast(^hw.Selection)&rt.message().bytes[0])^
					if s.version == hw.PAIRED_POLICY && s.session == coord.session {
						selection = s
						rt.close(stop)
						return
					}
				}
			}
			stop_unadmitted(coord_control, stop)
			coord_control = 0
			hw.lose_coordinator(&coord, coord.session)
		}
	}

	matched :: proc "contextless" (slot: int, lifetime: abi.PCI_Lifetime) -> bool {
		if !coord.online || !hw.selected(selection, coord.session, slot, lifetime) { return false }
		events, rc := rt.wait_events([]int{coord_control}, 0)
		return rc == 0 && !rt.is_ready(&events, coord_control)
	}

	hardware_stopped :: proc "contextless" () {
		retire(COORD_KEY)
		rt.invoke(abi.BOOT_STATUS, abi.FACTORY, int(abi.Boot_Stage.Coordinator_Stopped))
	}

	recover_hardware :: proc "contextless" (events: ^rt.Events) {
		if !rt.is_ready(events, coord_control) { return }
		wait := rt.invoke(abi.SYS_MAKE_WAIT, coord_control)
		exit, rc := rt.wait(wait)
		if rc != 0 || exit.kind == .None { rt.exit(1) }
		coord_exit, coord_control, selection = exit, 0, {}
		hw.lose_coordinator(&coord, coord.session)
		// No call, retry of an old request, or unverified regrant.
		if !start_hardware() { hardware_stopped() }
	}
}
