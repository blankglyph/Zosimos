package init

import "os:abi"
import "os:catalog"
import "os:image"
import "os:protocol"
import rt "os:native"

when #config(BOOT_PROGRESS_TEST, false) { probe_verified: bool }

// Only read-only boot queries use this path. A missed deadline rules out
// that device for this boot. It proves neither exit nor a failed mutation.
probe :: proc "contextless" (index: catalog.Index, endpoint: int, op: u64, expired: ^bool = nil) -> bool {
	rt.message()^ = {op=op}
	when abi.GPU_GRID {
		if op == protocol.PRESENT {
			rt.message().length = len(protocol.PRESENT_QUERY)
			copy(rt.message().bytes[:], transmute([]u8)string(protocol.PRESENT_QUERY))
		}
	}
	request := rt.submit(endpoint, abi.REPLY_VALUE)
	if request <= 0 { return false }
	deadline := rt.monotonic_ns()+2_000_000_000
	when #config(BOOT_PROGRESS_TEST, false) {
		_, keyboard := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)string("keyboard"))
		stalled := (op == protocol.KEY_READY) == (keyboard > 0)
		// Release the witness only after submitting the stalled request.
		if stalled && rt.set_ready(protocol.LAUNCH, true) != 0 { rt.exit(1) }
	}
	for {
		watches: [2+len(providers)]int
		watches[0], watches[1] = request, abi.SELF
		n := 2
		for p in providers { if p.control > 0 { watches[n] = p.control; n += 1 } }
		events, rc := rt.wait_until(watches[:n], deadline)
		if rc != 0 { rt.close(request); return false }
		if events.expired || rt.is_ready(&events, request) {
			if expired != nil { expired^ = events.expired }
			result, err := rt.collect(request, events.expired)
			if err != 0 { rt.close(request); return false }
			when #config(BOOT_PROGRESS_TEST, false) {
				if stalled {
					expected := abi.Request_Kind.Unknown if op == protocol.KEY_READY else abi.Request_Kind.Rejected
					temp := providers[protocol.TEMPORARY_SLOT]
					if !events.expired || result.kind != expected || temp.restarts != 1 ||
					   temp.control <= 0 || rt.set_ready(protocol.LAUNCH, false) != 0 { rt.exit(1) }
					probe_verified = true
				}
			}
			return !events.expired && result.kind == .Replied && result.value == 0 && rt.message().op == op
		}
		recover_storage(&events)
		if rt.is_ready(&events, abi.SELF) { serve_launch(index) }
	}
}
