#+build linux
package files

import "base:runtime"
import "core:sys/linux"
import "core:testing"
import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

when ODIN_TEST {
	// Exercise collect_save and the real packet encoders. Only the kernel
	// boundary is simulated. Record the order as seen by the two services.
	Save_Trace :: struct {
		writer: int,
		snapshot: string,
		collected, accepted, submitted: int,
		step: int,
	}
	trace: Save_Trace

	@(export, link_name="invoke")
	save_invoke :: proc "c" (number, a, b, c, d: int) -> int {
		context = runtime.default_context()
		switch number {
		case abi.SYS_COLLECT:
			assert(a == 10 && trace.collected == 0)
			result := cast(^abi.Request_Result)uintptr(abi.BUFFER + abi.REQUEST_RESULT_OFFSET)
			result^ = {.Replied, trace.writer}
			trace.step += 1
			trace.collected = trace.step
		case abi.SYS_CALL:
			m := rt.message()
			h, data, ok := protocol.draft_body(m)
			assert(a == 11 && c == abi.REPLY_VALUE && m.op == protocol.DRAFT_EDIT)
			assert(ok && h.action == .Accept_Proof && len(data) == 0 && trace.accepted == 0)
			trace.step += 1
			trace.accepted = trace.step
		case abi.SYS_CLOSE:
			assert(a == trace.writer)
		case abi.SYS_ENDPOINT_INFO:
			assert(a == 12)
			return abi.REPLY_VALUE
		case abi.SYS_SUBMIT:
			h, data, ok := fs.decode(rt.message())
			assert(a == 12 && b == abi.REPLY_VALUE && c == a && trace.submitted == 0)
			assert(ok && h.action == (fs.Action.Commit if trace.snapshot == "" else fs.Action.Write))
			assert(data == trace.snapshot)
			trace.step += 1
			trace.submitted = trace.step
			return 13
		case: panic("unexpected editor call")
		}
		return 0
	}

	@(test)
	accept_receipt_before_write_or_empty_commit :: proc(t: ^testing.T) {
		// Request a private host page at the ABI address. Never replace a mapping.
		page, err := linux.mmap(abi.BUFFER, abi.PAGE, {.READ,.WRITE}, {.PRIVATE,.ANONYMOUS})
		if !testing.expect(t, err == .NONE) { return }
		defer linux.munmap(page, abi.PAGE)
		if !testing.expect(t, uintptr(page) == abi.BUFFER) { return }

		for writer in ([]int{14, abi.DENIED}) {
			for snapshot in ([]string{"draft", ""}) {
				trace = {writer=writer, snapshot=snapshot}
				d := Draft{synced=true, checkpoint=11}
				target := 12
				tx := fs.replacement(target, 1, snapshot, 0)
				tx.request = 10
				started := false
				collect_save(&d, &tx, &target, false, &started)
				testing.expect(t, trace.collected == 1)
				if writer > 0 {
					testing.expect(t, started && tx.request == 13)
					testing.expectf(t, trace.accepted == 2 && trace.submitted == 3,
					                "Expected receipt before %v, got %v", tx.packet.action, trace)
				} else {
					testing.expect(t, !started && tx.request == 0 && tx.status == abi.DENIED)
					testing.expect(t, trace.accepted == 0 && trace.submitted == 0)
				}
			}
		}
	}
}
