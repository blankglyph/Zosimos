package kernel

import "os:abi"
import "base:intrinsics"

foreign {
	read_counter :: proc "c" () -> u64 ---
	read_clock :: proc "c" (port: u32) -> u32 ---
	apic_base :: proc "c" () -> u64 ---
	boot_irq_window :: proc "c" () -> u64 ---
}

ticks_per_slice: u32
QUANTUM_NS :: 10_000_000
SECOND_NS :: 1_000_000_000
PM_HZ :: 3_579_545
PM_MASK :: 0xff_ffff
CALIBRATION_TICKS :: PM_HZ/100
counter_origin, counter_hz: u64
pit_ns: int
alarm_ns: int = abi.FOREVER
APIC :: uintptr(0x30000000)
lapic :: proc "contextless" (reg: uintptr, value: u32) {
	intrinsics.volatile_store(cast(^u32)(APIC+reg), value)
}

// Bracket both counter reads with the 24-bit PM clock. A pause between
// them would skew every later alarm. Bound each endpoint to 50 us across
// a calibration window of at least 10 ms and use the midpoint as reference.
calibration_point :: proc "contextless" (before, after: u32) -> (u32, bool) {
	span := (after-before)&PM_MASK
	if span > PM_HZ/20_000 { return 0, false }
	return (before+span/2)&PM_MASK, true
}

// Keep the 10 ms legacy tick independent of task turns. Q35 calibrates against the ACPI PM clock.
// Mask IRQ0, retaining virtual-wire PIC delivery for the serial driver.
local_timer :: proc "contextless" (boot: ^abi.Boot) {
	if boot.ecam == 0 || boot.pm_timer == 0 || boot.local_apic != 0xfee00000 ||
	   apic_base()&~u64(0x100) != 0xfee00800 { return }
	platform_timer = boot.pm_timer
	leaf := boot_frame()
	table(kernel_pd)[APIC>>21] = leaf|PRESENT|WRITABLE
	table(leaf)[0] = boot.local_apic|PRESENT|WRITABLE|NX|0x18
	flush_page(u64(APIC))
	lapic(0xf0, 0x100 | 255) // Enable with the dedicated isr255 in cpu.asm.
	lapic(0x350, 0x700)
	lapic(0x3e0, 3)
	lapic(0x320, 0x10020)
	lapic(0x380, max(u32))
	start, initial: u32
	base: u64
	started, retried: bool
	for _ in 0..<1000000 {
		before := read_clock(boot.pm_timer)
		if started && (before-start)&PM_MASK < CALIBRATION_TICKS { continue }
		end := read_counter()
		current := intrinsics.volatile_load(cast(^u32)(APIC+0x390))
		point, ok := calibration_point(before, read_clock(boot.pm_timer))
		if !ok { continue }
		if !started {
			start, base, initial, started = point, end, current, true
			continue
		}
		elapsed := (point-start)&PM_MASK
		// A host pause can span the interval even with two narrow samples.
		// Discard both endpoints once, keeping the same total polling budget.
		if elapsed > PM_HZ/10 && !retried {
			started, retried = false, true
			continue
		}
		// One active CPU on diagnostic Q35. Calibrate a free-running clock
		// separately from the one-shot timer so indefinite idle needs no IRQ.
		if elapsed < CALIBRATION_TICKS || elapsed > PM_HZ/10 { break }
		if end <= base || end-base > 1_000_000_000 { break }
		hz := (end-base)*PM_HZ/u64(elapsed)
		if hz < 1_000_000 || hz > 16_000_000_000 { break }
		count := initial-current
		if count < 100 || count > 100000000 { break }
		counter_origin, counter_hz = end, hz
		ticks_per_slice = u32(u64(count)*PM_HZ/(100*u64(elapsed)))
		port_out(0x21, 0xff)
		lapic(0x380, 0)
		lapic(0x320, 32)
		log("Zosimos kernel: Q35 local timer\r\n")
		return
	}
	lapic(0x380, 0)
}

// The paired fixture has no PIT. Check delivery with the PIC masked and
// before any device grant. Neither a changing TSC nor a drained APIC count
// proves that a waiting task can wake. Never wait on the alarm being tested.
boot_timer_interrupt :: proc "contextless" () -> bool {
	if ticks_per_slice == 0 || counter_hz == 0 { return false }
	start := read_clock(platform_timer)
	before := read_counter()
	lapic(0x380, alarm_count(1_000_000, ticks_per_slice))
	defer lapic(0x380, 0)
	// Allow 100 ms for a 1 ms alarm. Bound even a frozen reference clock.
	for _ in 0..<1_000_000 {
		vector := boot_irq_window()
		if vector != 0 {
			drained := intrinsics.volatile_load(cast(^u32)(APIC+0x390)) == 0
			lapic(0xb0, 0)
			return vector == 32 && drained && read_counter() > before
		}
		if (read_clock(platform_timer)-start)&PM_MASK > PM_HZ/10 { break }
	}
	return false
}

// Split seconds before scaling to keep the fractional product in range.
counter_ns :: proc "contextless" (ticks, hz: u64) -> int {
	seconds, fraction := ticks/hz, ticks%hz
	if seconds > u64(max(int))/SECOND_NS { return max(int) }
	ns := seconds*SECOND_NS + fraction*SECOND_NS/hz
	return int(min(ns, u64(max(int))))
}

monotonic_ns :: proc "contextless" () -> int {
	when ODIN_OS == .Freestanding {
		if counter_hz != 0 { return counter_ns(read_counter()-counter_origin, counter_hz) }
	}
	return pit_ns
}

// Round legacy timeouts to global 10 ms boundaries once. Early alarms
// never consume a tick. Only the final boundary needs an interrupt.
tick_deadline :: proc "contextless" (now, ms: int) -> int {
	ticks := now/QUANTUM_NS + 1 + (ms-1)/10
	if ticks > max(int)/QUANTUM_NS { return max(int) }
	return ticks*QUANTUM_NS
}

earlier :: proc "contextless" (a, b: int) -> int {
	if a < 0 { return b }
	if b < 0 { return a }
	return min(a, b)
}

// Round up to at least one count. Long waits are rechecked at the APIC
// range limit. Bound the nanosecond product before multiplying.
alarm_count :: proc "contextless" (delay: int, rate: u32) -> u32 {
	if delay <= 0 { return 1 }
	if u64(delay) > u64(max(u32))*QUANTUM_NS/u64(rate) { return max(u32) }
	return u32((u64(delay)*u64(rate) + QUANTUM_NS-1)/QUANTUM_NS)
}

// While busy, an earlier alarm is safe across a change of running task.
// It prompts a fresh scan without advancing time or consuming a turn.
// Before halting, move it to the exact next wakeup or disable it.
reuse_alarm :: proc "contextless" (now, armed, due: int, running: bool) -> bool {
	return armed == due || (running && armed > now && armed < due)
}

arm :: proc "contextless" (now, due: int, running: bool) {
	if ticks_per_slice == 0 || reuse_alarm(now, alarm_ns, due, running) { return }
	when TRACE_SCHEDULER { schedule_log.writes += 1 }
	if due < 0 {
		lapic(0x380, 0)
	} else {
		lapic(0x380, alarm_count(due-now, ticks_per_slice))
	}
	alarm_ns = due
}

serial_mask :: proc "contextless" (masked: bool) {
	mask_pic_line(.Serial, masked)
}

// IRQ7 is reserved for spurious vector 39. Leave the IRQ2 cascade masked
// until slave routing and the distinct spurious IRQ15 acknowledgement exist.
Pic_Line :: enum uint { Host_Notice = 3, Serial = 4 }

pic_mask :: proc "contextless" (old: u8, line: Pic_Line, masked: bool) -> u8 {
	bit := u8(1)<<uint(line)
	return old|bit if masked else old &~ bit
}

// Neither serial device owns the other's mask or the PIT.
mask_pic_line :: proc "contextless" (line: Pic_Line, masked: bool) {
	port_out(0x21, pic_mask(port_in(0x21), line, masked))
}
