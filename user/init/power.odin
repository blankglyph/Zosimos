package init

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

configured :: proc "contextless" (i: int) -> bool {
	if i == protocol.TEMPORARY_SLOT { return true }
	if !persistent { return i == 0 }
	return mounts.volumes[i] != 0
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
	       m.bytes[1] <= protocol.REBOOT
}

// The shell waits for I/O. Init only inspects local command records and
// kernel readiness on the current provider, never an earlier instance.
power_request :: proc "contextless" (m: ^abi.Message, count: int) -> int {
	if !valid_power_step(m, count) { return abi.INVALID }
	action := int(m.bytes[1])
	if !storage_enabled || persistent && mounts.volumes == {} { return fs.OFFLINE }
	for &record in commands {
		refresh_command(&record)
		if record.row.id != 0 { return abi.BUSY }
	}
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
		if action < len(providers) && i != action || !configured(i) { continue }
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
