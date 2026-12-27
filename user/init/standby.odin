package init

import "os:abi"
import hw "os:drivers"
import rt "os:native"
import "os:protocol"

when abi.OFFLINE_KIT {
	// One bounded consultation at a time. No device is attached or
	// allocated while waiting for the coordinator or a user decision.
	Standby :: struct {
		pending, spent: bool,
		choice: hw.Selection,
	}
	spare_point, spare_keys: Standby
	keyboard_right: int

	add_notice :: proc "contextless" (start: ^abi.Startup, child, role: int) -> int {
		slot := protocol.add_grant(start,protocol.HOST_NOTICE)
		if slot < 0 { return slot }
		rc := rt.invoke(abi.SYS_GRANT,child,slot,abi.FACTORY,role)
		if rc == abi.NOT_FOUND {
			start.grants[slot] = {}
			// Only absence at device setup selects the two-prompt path.
			if role == abi.HOST_RETRY { local_retry = true }
			return 0
		}
		return rc
	}

	retry_notice :: proc "contextless" (enable: bool) -> bool {
		if input_service.wait > 0 || grid.input > 0 || grid.keyboard <= 0 { return false }
		rc := rt.invoke(abi.HOST_ROUTE,abi.FACTORY,grid.keyboard,int(enable),abi.HOST_VERSION)
		return rc == 0
	}

	protect_keyboard :: proc "contextless" () -> bool {
		if spare_keys.spent || !has_standby(abi.SPARE_KEYBOARD) { return false }
		id := abi.pci_observation(rt.startup(),abi.SPARE_KEYBOARD).lifetime
		return rt.invoke(abi.PCI_HOLD_KEYBOARD,abi.FACTORY,grid.keyboard,int(id),abi.PAIRED_POLICY) == 0
	}

	release_keyboard :: proc "contextless" () {
		if keyboard_right > 0 { rt.close(keyboard_right); keyboard_right = 0 }
		rt.invoke(abi.PCI_HOLD_KEYBOARD,abi.FACTORY,0,0,abi.PAIRED_POLICY)
	}

	// Init sees this indication only on the current input service's
	// collected exit. Park was submitted independently on the retained
	// control. Refusals, errors and replies racing expiry never qualify.
	persistent_failure :: proc "contextless" (checked: int, expired: bool, result: abi.Request_Result, rc: int) -> bool {
		if !expired || rc != 0 || result.value != abi.CANCELLED ||
		   result.kind != .Rejected && result.kind != .Unknown || checked <= 0 || checked != grid.keyboard ||
		   keyboard_right <= 0 || stopped != .Input || phase != .Park || prompt_pending || restoring ||
		   display_watch <= 0 || !coord.online || coord_control <= 0 { return false }
		live, status := rt.wait_events([]int{coord_control,checked,display_watch},0)
		if status != 0 || live.result.ready != 0 || live.result.closed != 0 ||
		   !driver_active(grid.display,abi.GPU_SLOT) || !protect_keyboard() { return false }
		stop := keyboard_right
		keyboard_right = 0
		killed := rt.invoke(abi.SYS_TERMINATE,stop)
		rt.close(stop)
		if killed != 0 { return false }
		// A successful termination is synchronous. Still collect the
		// exact completion and require quarantine before matching.
		keyboard_exited(true)
		return true
	}

	keyboard_slot :: proc "contextless" () -> int {
		return abi.SPARE_KEYBOARD if spare_keys.spent else abi.KEYBOARD_SLOT
	}

	// A closed event endpoint or an overdue read is insufficient.
	// Convert only the current, ready control into its unique exit wait.
	keyboard_exited :: proc "contextless" (terminated := false) {
		if keyboard_right > 0 { rt.close(keyboard_right); keyboard_right = 0 }
		wait := rt.invoke(abi.SYS_MAKE_WAIT,grid.keyboard)
		grid.keyboard = 0
		result, rc := rt.wait(wait)
		if rc != 0 || result.kind == .None { rt.exit(1) }
		eligible := !prompt_pending && (stopped == .None || terminated && result.kind == .Terminated) &&
		            !restoring && display_watch > 0 &&
		            !spare_keys.spent && coord.online && retired_input(abi.SPARE_KEYBOARD)
		finish_startup(.Keyboard_Lost)
		spare_keys.pending = eligible
		if !eligible { release_keyboard(); stop_grid(.Keyboard); return }
		if terminated { stopped,phase = .Standby,.Freeze }
		else { stop_grid(.Standby) }
	}

	replace_keyboard :: proc "contextless" () -> bool {
		defer release_keyboard()
		if grid.keyboard != 0 || spare_keys.spent || spare_keys.choice.session == 0 ||
		   !retired_input(abi.SPARE_KEYBOARD) || !driver_active(grid.display,abi.GPU_SLOT) { return false }
		spare_keys.spent = true
		selection, spare_keys.choice = spare_keys.choice, {}
		defer selection = {}
		owner := launch_role("keyboard","keyboard",.Keyboard,KEYBOARD_KEY,abi.SPARE_KEYBOARD)
		if owner <= 0 { return false }
		// Only init can reach this child until the displayed F12 exchange.
		grid.keyboard = owner
		return true
	}
	matching: struct {
		request, endpoint, due, role: int,
		session: u64,
	}

	previous_role :: proc "contextless" (role: int) -> int {
		return abi.KEYBOARD_SLOT if role == abi.SPARE_KEYBOARD else abi.POINTER_SLOT
	}

	has_standby :: proc "contextless" (role: int) -> bool {
		if role != abi.SPARE_POINTER && role != abi.SPARE_KEYBOARD { return false }
		primary := abi.pci_observation(rt.startup(),previous_role(role))
		spare := abi.pci_observation(rt.startup(),role)
		return primary.lifetime != 0 && spare.lifetime != 0 && primary.lifetime != spare.lifetime &&
		       primary.id == abi.VIRTIO_INPUT && spare.id == primary.id &&
		       spare.class_revision>>16 == primary.class_revision>>16
	}

	retired_input :: proc "contextless" (role: int) -> bool {
		if !has_standby(role) { return false }
		old := previous_role(role)
		id := abi.pci_observation(rt.startup(),old).lifetime
		return rt.invoke(abi.PCI_GRANT_STATE,0,old,int(id)) == int(abi.PCI_Grant_State.Quarantined)
	}

	begin_match :: proc "contextless" (role: int) {
		s := &spare_keys if role == abi.SPARE_KEYBOARD else &spare_point
		if matching.request > 0 || !s.pending || s.spent { return }
		s.pending = false
		if !coord.online || coord_control <= 0 || !retired_input(role) { return }
		h := rt.invoke(abi.SYS_CONTROL_ENDPOINT,coord_control,hw.SELECT_STANDBY)
		if h <= 0 { return }
		check := hw.Standby_Check{hw.PAIRED_POLICY,coord.session,u32(role),keyboard_modes,
		                          abi.pci_observation(rt.startup(),previous_role(role)).lifetime,
		                          abi.pci_observation(rt.startup(),role).lifetime}
		m := rt.message()
		m^ = {op=hw.SELECT_STANDBY,length=size_of(check)}
		copy(m.bytes[:],(cast(^[size_of(check)]u8)&check)[:])
		req := rt.submit(h,abi.REPLY_VALUE)
		if req <= 0 { rt.close(h); return }
		matching = {req,h,rt.monotonic_ns()+2_000_000_000,role,coord.session}
	}

	finish_match :: proc "contextless" (events: ^rt.Events) {
		q := matching
		if q.request == 0 { return }
		expired := rt.monotonic_ns() >= q.due
		pause := events == nil
		if !pause && !expired && !rt.is_ready(events,q.request) { return }
		matching = {}
		result, rc := rt.collect(q.request,expired || pause)
		rt.close(q.endpoint)
		if rc != 0 { rt.close(q.request); return }
		// A completed reply wins the cancellation race. The consultation
		// itself cannot grant access. Only an undelivered answer may be
		// requested again once the new desktop confirms readiness.
		if pause && !expired && q.role == abi.SPARE_POINTER && result.value == abi.CANCELLED &&
		   (result.kind == .Rejected || result.kind == .Unknown) {
			spare_point.pending = !spare_point.spent
			return
		}
		m := rt.message()
		if expired || result.kind != .Replied || result.value != 0 || m.op != hw.SELECT_STANDBY ||
		   m.length != size_of(hw.Selection) || q.session != coord.session || !coord.online ||
		   !retired_input(q.role) { return }
		choice := (cast(^hw.Selection)&m.bytes[0])^
		if !hw.selected(choice,q.session,q.role,abi.pci_observation(rt.startup(),q.role).lifetime) { return }
		for role, i in hw.PAIRED_ROLES {
			if role != q.role && (choice.devices[i] != 0 || choice.builds[i] != 0) { return }
		}
		if q.role == abi.SPARE_POINTER {
			spare_point.choice = choice
			if stopped == .None && rt.set_ready(protocol.POINT_SPARE,true) != 0 { spare_point.choice = {} }
		} else { spare_keys.choice = choice }
	}

	forget_matches :: proc "contextless" () {
		for role in ([2]int{abi.SPARE_KEYBOARD,abi.SPARE_POINTER}) {
			s := &spare_keys if role == abi.SPARE_KEYBOARD else &spare_point
			if !s.spent && (s.choice.session != 0 || matching.role == role) { s.pending = true }
			s.choice = {}
		}
		if matching.request > 0 { rt.close(matching.request); rt.close(matching.endpoint); matching = {} }
		rt.set_ready(protocol.POINT_SPARE,false)
	}

	replace_point :: proc "contextless" (m: ^abi.Message, count: int) -> int {
		if m.length != 0 || count != 0 { return abi.INVALID }
		if stopped != .None || restoring || grid.pointer != 0 || grid.input <= 0 || spare_point.spent ||
		   spare_point.choice.session == 0 || !retired_input(abi.SPARE_POINTER) { return abi.DENIED }
		rt.set_ready(protocol.POINT_SPARE,false)
		spare_point.spent = true
		selection,spare_point.choice = spare_point.choice,{}
		defer selection = {}
		driver := launch_role("pointer","pointer",.Pointer,input_slot=abi.SPARE_POINTER)
		if driver <= 0 { return abi.DENIED }
		grid.pointer = driver
		return rt.invoke(abi.SYS_CONTROL_ENDPOINT,driver,protocol.POINTER_READ)
	}
}
