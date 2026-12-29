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
		// An uncollected exit still belongs to the live instance.
		p.control = 11
		testing.expect_value(t, power_provider(slot, p), 11)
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
	p.control = 11
	testing.expect_value(t, power_provider(slot, p), 11)
}

@(test)
retirement_is_limited_to_the_dedicated_ram_role :: proc(t: ^testing.T) {
	p := Provider{role=.Storage, restarts=fs.PROVIDER_ATTEMPTS-1, control=12}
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
only_a_volume_without_a_started_provider_may_be_left_out :: proc(t: ^testing.T) {
	defer { persistent, mounts, served, providers = false, {}, {}, {} }
	temporary :: protocol.TEMPORARY_SLOT
	// The all-RAM profile has one volume and never leaves it out.
	testing.expect_value(t, power_duty(0), Power_Duty.Barrier)
	testing.expect_value(t, power_duty(1), Power_Duty.None)
	persistent = true
	// Nothing is known about a record init could not read, and nothing ever ran.
	for i in 0..<fs.VOLUMES { testing.expect_value(t, power_duty(i), Power_Duty.Unused) }
	mounts.volumes = {7, 8, 0}
	for i in 0..<2 { testing.expect_value(t, power_duty(i), Power_Duty.Unused) }
	testing.expect_value(t, power_duty(2), Power_Duty.None)
	// Each volume counts by itself. One that ran keeps its duty, whatever became of it.
	served[1] = true
	testing.expect_value(t, power_duty(0), Power_Duty.Unused)
	for p in ([4]Provider{{control=9}, {}, {restarts=fs.PROVIDER_ATTEMPTS-1}, {restarts=fs.PROVIDER_ATTEMPTS-1, final_exit=true}}) {
		providers[1] = p
		testing.expect_value(t, power_duty(1), Power_Duty.Barrier)
	}
	// Losing the record or the whole table must not lose that requirement.
	mounts = {}
	testing.expect_value(t, power_duty(1), Power_Duty.Barrier)
	served = true
	for i in 0..<fs.VOLUMES { testing.expect_value(t, power_duty(i), Power_Duty.Barrier) }
	testing.expect_value(t, power_duty(temporary), Power_Duty.Barrier)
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
	m.op = protocol.SHUTDOWN_STEP
	testing.expect(t, !valid_power_step(&m, 0))
	for step in 0..=protocol.SHUTDOWN {
		m.bytes[1] = u8(step)
		testing.expect(t, valid_power_step(&m, 0))
	}
	m.bytes[1] = protocol.REBOOT+1
	testing.expect(t, !valid_power_step(&m, 0))
}
