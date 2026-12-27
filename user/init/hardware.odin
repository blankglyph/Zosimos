package init

import "os:abi"
import "os:catalog"
import hw "os:drivers"
import rt "os:native"

when abi.OFFLINE_KIT {
	COORD_KEY :: SESSION_KEY+2
	#assert(COORD_KEY == abi.COORDINATOR_KEY)
	coord_stop, pending_display: int
	boot_index: catalog.Index
	coord: hw.Coordinator
	coord_control: int
	coord_exit: abi.Completion
	selection: hw.Selection
	match_failed: bool
	keyboard_modes: u32

	start_hardware :: proc "contextless" (access: ^int = nil) -> bool {
		if !hw.start_coordinator(&coord, 3) { return false }
		start := rt.startup()
		view := cast(^abi.PCI_View)&start.data[0]
		if start.data_len != size_of(abi.PCI_View) || view.version != abi.PCI_VIEW_VERSION {
			hw.lose_coordinator(&coord, coord.session)
			return false
		}
		if coord.session == 1 { keyboard_modes = view.keyboard_modes }
		v := hw.Paired_View{keyboard_modes=keyboard_modes&view.keyboard_modes,version=hw.PAIRED_POLICY, session=coord.session, boot_address=view.boot_address,
		                    boot=view.slots[0], origin=view.origin}
		for slot, i in hw.PAIRED_ROLES {
			v.devices[i] = view.slots[slot]
			control := grid.display if i == 0 else 0
			if slot == (abi.SPARE_KEYBOARD if spare_keys.spent else abi.KEYBOARD_SLOT) { control = grid.keyboard }
			if slot == (abi.SPARE_POINTER if spare_point.spent else abi.POINTER_SLOT) { control = grid.pointer }
			if slot >= DISK_SLOT && slot < DISK_SLOT+len(controllers) { control = controllers[slot-DISK_SLOT] }
			if i == 0 && control <= 0 { control = pending_display }
			if control <= 0 && i != 1 && i < 5 { continue }
			if v.devices[i].lifetime == 0 { continue }
			status := rt.invoke(abi.PCI_GRANT_STATE, control, slot, int(v.devices[i].lifetime))
			if status > 0 && status <= int(abi.PCI_Grant_State.Quarantined) { v.grants[i] = u8(status) }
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
						coord_stop = stop
						return
					}
				}
			}
			stop_unadmitted(coord_control, stop)
			coord_control = 0
			hw.lose_coordinator(&coord, coord.session)
		}
	}

	// Review the current grant before asking the kernel to commit it.
	// An expired control is checked again inside ATTACH, with no scheduling
	// point between validation and the first possible hardware effect.
	prepare_selection :: proc "contextless" (slot: int, lifetime: abi.PCI_Lifetime) -> int {
		if !coord.online || !hw.selected(selection, coord.session, slot, lifetime) {
			if slot == abi.GPU_SLOT || slot == abi.KEYBOARD_SLOT { match_failed = true }
			return abi.DENIED
		}
		events, rc := rt.wait_events([]int{coord_control}, 0)
		if rc != 0 { return abi.DENIED }
		if rt.is_ready(&events, coord_control) { return abi.SELECT_AGAIN }
		if (slot == abi.KEYBOARD_SLOT || slot == abi.SPARE_KEYBOARD) && selection.keyboard_modes != keyboard_modes { return abi.SELECT_AGAIN }
		for role, i in hw.PAIRED_ROLES {
			if role != slot { continue }
			request := cast(^abi.Paired_Attachment)uintptr(abi.BUFFER+abi.ATTACHMENT_OFFSET)
			request^ = {hw.PAIRED_POLICY, u64(coord_control), u32(selection.builds[i]), keyboard_modes}
			return 0
		}
		return abi.DENIED
	}

	// Only called after aborting an inert child. Discard the old session
	// and any pending results. Each attempt consumes the same bounded
	// restart allowance as ordinary supervision.
	rematch :: proc "contextless" () -> bool {
		if coord_stop <= 0 || coord_control <= 0 { return false }
		stop_unadmitted(coord_control,coord_stop)
		coord_stop, coord_control, selection = 0, 0, {}
		hw.lose_coordinator(&coord,coord.session)
		select_hardware(boot_index)
		return coord.online
	}

	finish_selection :: proc "contextless" () {
		if coord_stop > 0 { rt.close(coord_stop) }
		coord_stop, pending_display, selection = 0, 0, {}
	}

	keyboard_key :: proc "contextless" () -> string {
		return "keyboard32" if selection.builds[6 if spare_keys.spent else 1] == hw.SHORT_KEYS else "keyboard"
	}

	storage_notice :: proc "contextless" () -> abi.Boot_Stage {
		view := cast(^abi.PCI_View)&rt.startup().data[0]
		if view.version != abi.PCI_VIEW_VERSION { return .Storage_Offline }
		// More memory cannot supply a missing disk or separate two that matched.
		if view.data_candidates == 0 { return .Disk_Absent }
		if drive_shared || view.data_candidates > 1 && view.slots[DISK_SLOT].lifetime == 0 { return .Disk_Ambiguous }
		if drive_unknown { return .Disk_Unrecognized }
		if storage_short { return .Storage_Memory }
		if view.data_candidates == max(u32) || !coord.online { return .Storage_Offline }
		if view.boot_address == 0 || view.origin.status != .Captured { return .Origin_Unverified }
		if selection.builds[2] == 0 { return .Storage_Offline }
		return .Issuer_Unavailable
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
		forget_matches()
		hw.lose_coordinator(&coord, coord.session)
		// No call, retry of an old request, or unverified regrant.
		if !start_hardware() { hardware_stopped() }
	}
}
