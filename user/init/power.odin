package init

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

Power_Duty :: enum { None, Unused, Barrier }

// Only a provider that ran can have accepted a write. launch_provider records
// each real start and nothing clears it before the next boot. A failed lookup,
// a missing endpoint or a dead provider therefore never excuses a volume.
power_duty :: proc "contextless" (i: int) -> Power_Duty {
	if i == protocol.TEMPORARY_SLOT { return .Barrier }
	if !persistent { return .Barrier if i == 0 else .None }
	if served[i] { return .Barrier }
	// A record init could not read names no volume. All of them are missing.
	return .Unused if mounts.volumes[i] != 0 || mounts.volumes == {} else .None
}

// The temporary slot is outside the disk table. Its Storage role gets
// no driver or disk mapping. Neither the slot nor a restart-limit error
// alone permits omission. This rule applies again at the final check.
power_provider :: proc "contextless" (i: int, p: Provider) -> int {
	access := provider_access(p)
	if i == protocol.TEMPORARY_SLOT && p.role == .Storage &&
	   p.final_exit && access == fs.RESTART_LIMIT {
		return protocol.TEMPORARY_RETIRED
	}
	return access
}

valid_power_step :: proc "contextless" (m: ^abi.Message, count: int) -> bool {
	return count == 0 && m.length == 2 && m.bytes[0] == protocol.POWER_VERSION &&
	       m.bytes[1] <= protocol.REBOOT && (m.op != protocol.SHUTDOWN_STEP || m.bytes[1] != protocol.REBOOT)
}

// The shell waits for I/O. Init only inspects local lifetimes and
// kernel readiness on the current provider, never an earlier instance.
power_request :: proc "contextless" (m: ^abi.Message, count: int) -> int {
	if !valid_power_step(m, count) { return abi.INVALID }
	action := int(m.bytes[1])
	if !storage_enabled { return fs.OFFLINE }
	when abi.OFFLINE_KIT { if installed_window.wait > 0 || installed_window.state.phase == .Prepared { return protocol.WINDOW_BUSY } }
	for &record in commands {
		refresh_command(&record)
		if record.row.id != 0 { return abi.BUSY }
	}
	collect_builds()
	if builds_pending(&builds_in_use) { return abi.BUSY }
	for session in grid.sessions {
		if session <= 0 { continue }
		status := rt.invoke(abi.SYS_CONTROL_ENDPOINT, session, protocol.DRAFT_PENDING)
		if status <= 0 { return status }
		events, rc := rt.wait_events([]int{status}, 0)
		rt.close(status)
		if rc != 0 || rt.is_closed(&events, status) || rt.is_ready(&events, status) {
			return protocol.DRAFT_BLOCKED
		}
	}
	for i in 0..<len(providers) {
		if action < len(providers) && i != action { continue }
		duty := power_duty(i)
		if action < len(providers) && duty == .Unused { return protocol.STORAGE_UNUSED }
		if duty != .Barrier { continue }
		provider := power_provider(i, providers[i])
		if provider == protocol.TEMPORARY_RETIRED && action >= len(providers) { continue }
		if provider <= 0 { return provider }
		endpoint := rt.invoke(abi.SYS_CONTROL_ENDPOINT, provider, fs.QUIESCE, 1)
		if endpoint <= 0 { return fs.OFFLINE }
		if action < len(providers) { return endpoint }
		events, rc := rt.wait_events([]int{endpoint}, 0)
		rt.close(endpoint)
		if rc != 0 || !rt.is_ready(&events, endpoint) { return fs.OFFLINE }
	}
	if action < len(providers) { return abi.NOT_FOUND }
	mode := abi.POWER_RESET if action == protocol.REBOOT else abi.POWER_OFF
	return rt.invoke(abi.SYS_POWER, abi.FACTORY, mode, abi.VERSION)
}

when abi.OFFLINE_KIT {
	// The scene names neither a program nor an action. Return only a
	// completion. The ordinary launch path refuses under resource pressure.
	menu_shutdown :: proc "contextless" (m: ^abi.Message, count: int) -> int {
		if count != 0 || m.length != 0 { return abi.INVALID }
		if !large_grid || stopped != .None || scene_service.wait <= 0 { return abi.CLOSED }
		child := launch_role("shell","power-off",.Shutdown)
		if child <= 0 { return child }
		wait := rt.invoke(abi.SYS_MAKE_WAIT,child)
		if wait <= 0 { rt.close(child) }
		return wait
	}
}
