#+build !freestanding
package init

import "core:testing"
import "os:abi"
import "os:protocol"
import fs "os:storage"

@(test)
only_collected_final_exit_can_replace_a_temporary_barrier :: proc(t: ^testing.T) {
	slot :: protocol.TEMPORARY_SLOT
	p := Provider{role=.Storage}
	testing.expect_value(t, power_provider(slot, p), fs.OFFLINE)
	for attempt in 0..<fs.PROVIDER_ATTEMPTS {
		p.control, p.watch = 11, 12
		testing.expect_value(t, power_provider(slot, p), 11)
		// Losing the endpoint leaves an uncollected wait.
		p.control, p.watch = 0, 13
		testing.expect_value(t, power_provider(slot, p), fs.OFFLINE)
		retry := provider_exited(&p)
		testing.expect_value(t, retry, attempt+1 < fs.PROVIDER_ATTEMPTS)
		if retry {
			// A failed launch can spend the last attempt without ever
			// creating a process whose exit init can collect.
			testing.expect(t, power_provider(slot, p) != protocol.TEMPORARY_RETIRED)
		}
	}
	testing.expect_value(t, provider_access(p), fs.RESTART_LIMIT)
	testing.expect_value(t, power_provider(slot, p), protocol.TEMPORARY_RETIRED)
	// A live or pending instance always takes precedence.
	p.watch = 13
	testing.expect_value(t, power_provider(slot, p), fs.OFFLINE)
	p.control = 11
	testing.expect_value(t, power_provider(slot, p), 11)
}

@(test)
retirement_is_limited_to_the_dedicated_ram_role :: proc(t: ^testing.T) {
	p := Provider{role=.Storage, restarts=fs.PROVIDER_ATTEMPTS-1, watch=12}
	testing.expect(t, !provider_exited(&p))
	for i in 0..<protocol.TEMPORARY_SLOT {
		// Also protect the main volume of the all-RAM profile.
		testing.expect_value(t, power_provider(i, p), fs.RESTART_LIMIT)
	}
	p.role = .Disk
	for i in 0..<protocol.POWER_SLOTS {
		testing.expect_value(t, power_provider(i, p), fs.RESTART_LIMIT)
	}
}

@(test)
power_protocol_rejects_incompatible_requests :: proc(t: ^testing.T) {
	m := abi.Message{op=protocol.POWER_METHOD, length=2}
	m.bytes[0] = protocol.POWER_VERSION-1
	testing.expect(t, !valid_power_step(&m, 0))
	m.bytes[0] = protocol.POWER_VERSION
	m.bytes[1] = protocol.REBOOT
	testing.expect(t, valid_power_step(&m, 0))
	testing.expect(t, !valid_power_step(&m, 1))
	m.bytes[1] = protocol.REBOOT+1
	testing.expect(t, !valid_power_step(&m, 0))
}
