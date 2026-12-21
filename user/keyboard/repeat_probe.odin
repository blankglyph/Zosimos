package keyboard

import "os:protocol"
import rt "os:native"

REPEAT_TEST :: #config(REPEAT_TEST, false)

when REPEAT_TEST {
	// QMP supplies real down/up pairs. F1 enables simulated device
	// repeats. An empty expiry poll then collides with a value-2 report
	// every time. F2 supplies another between deadlines. F3 supplies
	// a repeat of ] after the shortcut has cancelled the original hold.
	enabled: bool
	held: u16
	collisions: [2]int
	reports: [3]int

	repeat_report :: proc "contextless" (key: protocol.Key, ready: bool) -> (protocol.Key, bool) {
		if ready && key.code == 59 && key.value == 1 {
			if enabled {
				for count in collisions { if count < 4 { rt.exit(1) } }
				for count in reports { if count < 4 { rt.exit(1) } }
			}
			enabled = !enabled
			collisions, reports = {}, {}
		}
		if !enabled { return key, ready }
		if ready {
			if key.code == 60 && key.value == 1 && held != 0 {
				reports[int(held == 14)] += 1
				return {held, 2}, true
			}
			if key.code == 61 && key.value == 1 {
				reports[2] += 1
				return {27, 2}, true
			}
			if key.value == 1 && (key.code == 30 || key.code == 14) { held = key.code }
			if key.value == 0 && key.code == held { held = 0 }
			return key, true
		}
		if held == 0 { return {}, false }
		collisions[int(held == 14)] += 1
		return {held, 2}, true
	}
}
