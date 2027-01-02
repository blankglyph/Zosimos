#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
draft_upload_deltas_and_retirement :: proc(t: ^testing.T) {
	stack := Job_Stack{count=2}
	stack.jobs[1].role = .Editor
	d: Draft_Store
	m: abi.Message
	edit :: protocol.DRAFT_EDIT
	protocol.draft_packet(&m, edit, {action=.Seed, count=4}, []u8{'a','b'})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	testing.expect_value(t, draft_access(&d, 1), abi.NOT_FOUND)
	protocol.draft_packet(&m, edit, {action=.Seed, offset=3, count=4}, []u8{'c'})
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.INVALID)
	retire_draft(&d, 1)
	testing.expect(t, d == {})
	// The maximum document fits in one store, even across packet boundaries.
	chunk: [protocol.DRAFT_CHUNK]u8
	for &b, i in chunk { b = u8(i%26)+'a' }
	for offset := 0; offset < len(d.bytes); offset += len(chunk) {
		part := chunk[:min(len(chunk), len(d.bytes)-offset)]
		protocol.draft_packet(&m, edit, {action=.Seed, offset=u16(offset), count=len(d.bytes), caret=1}, part)
		testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	}
	before := d
	protocol.draft_packet(&m, edit, {action=.Change, offset=1, caret=2}, []u8{'x'})
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.INVALID)
	protocol.draft_packet(&m, edit, {action=.Change, offset=4095, count=2})
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.INVALID)
	protocol.draft_packet(&m, edit, {action=.Change, offset=1, count=1, caret=4096})
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.INVALID)
	testing.expect(t, d == before)
	protocol.draft_packet(&m, edit, {action=.Change, offset=1, count=2, caret=1})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	protocol.draft_packet(&m, edit, {action=.Change, offset=1, caret=3}, []u8{'\r','\n'})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	retire_draft(&d, 0)
	testing.expect_value(t, draft_access(&d, 1), 0)
	protocol.draft_packet(&m, edit, {action=.Read})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	h, data, ok := protocol.draft_body(&m)
	testing.expect(t, ok && h.caret == 3 && h.count == 4096 && string(data[:4]) == "a\r\nd")
	testing.expect(t, string(d.bytes[3:]) == string(before.bytes[3:]))
	protocol.draft_packet(&m, edit, {action=.Clear})
	m.bytes[0] += 1
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.INVALID)
	m.bytes[0] -= 1
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	testing.expect(t, d == {})
}

@(test)
only_the_original_context_can_recover :: proc(t: ^testing.T) {
	stack := Job_Stack{count=3}
	stack.jobs[1].role = .Workspace
	stack.jobs[2].role = .Editor
	d: Draft_Store
	m: abi.Message
	admin :: protocol.DRAFT_ADMIN
	edit :: protocol.DRAFT_EDIT
	protocol.draft_packet(&m, edit, {action=.Seed}) // A deletion to empty is recoverable.
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	protocol.draft_packet(&m, edit, {action=.Proof}, []u8{7})
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.DENIED)
	m.op = admin
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	protocol.draft_packet(&m, edit, {action=.Accept_Proof})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	protocol.draft_packet(&m, admin, {action=.Query})
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.DENIED)
	stack.count = 2
	retire_draft(&d, 2)
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	_, data, ok := protocol.draft_body(&m)
	testing.expect(t, ok && len(data) == 1 && data[0] == 7)
	stack.count = 3
	protocol.draft_packet(&m, admin, {action=.Proof}, []u8{8})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	protocol.draft_packet(&m, edit, {action=.Accept_Proof})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	protocol.draft_packet(&m, edit, {action=.Resolved})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	testing.expect(t, d.earlier_unknown && d.proof_size == 0)
	retire_draft(&d, 1)
	protocol.draft_packet(&m, edit, {action=.Read})
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.DENIED)
	stack.count = 2 // Same depth, new workspace.
	protocol.draft_packet(&m, admin, {action=.Drop})
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.DENIED)
	stack.count = 1
	protocol.draft_packet(&m, admin, {action=.Query})
	testing.expect_value(t, draft_request(&d, &stack, &m), protocol.DRAFT_ORPHAN)
	protocol.draft_packet(&m, admin, {action=.Drop})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	testing.expect(t, d == {})
}

@(test)
only_a_delivered_writer_changes_recovery_history :: proc(t: ^testing.T) {
	stack := Job_Stack{count=2}
	stack.jobs[1].role = .Editor
	d := Draft_Store{owner=1}
	m: abi.Message
	edit :: protocol.DRAFT_EDIT
	admin :: protocol.DRAFT_ADMIN

	// A stop before the first delivery must leave no receipt to check.
	protocol.draft_packet(&m, admin, {action=.Proof}, []u8{1})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	retire_draft(&d, 1)
	stack.count = 1
	protocol.draft_packet(&m, admin, {action=.Query})
	testing.expect_value(t, draft_request(&d, &stack, &m), 0)
	_, data, ok := protocol.draft_body(&m)
	testing.expect(t, ok && len(data) == 0 && !d.earlier_unknown)
	stack.count = 2
	protocol.draft_packet(&m, edit, {action=.Accept_Proof})
	testing.expect_value(t, draft_request(&d, &stack, &m), abi.DENIED)

	// A refused rescue must preserve the current proof, including any
	// genuine uncertainty from still earlier writers.
	for earlier in ([]bool{false, true}) {
		d = {owner=1, earlier_unknown=earlier}
		protocol.draft_packet(&m, admin, {action=.Proof}, []u8{2})
		testing.expect_value(t, draft_request(&d, &stack, &m), 0)
		protocol.draft_packet(&m, admin, {action=.Accept_Proof})
		testing.expect_value(t, draft_request(&d, &stack, &m), abi.DENIED)
		protocol.draft_packet(&m, edit, {action=.Accept_Proof}, []u8{9})
		testing.expect_value(t, draft_request(&d, &stack, &m), abi.INVALID)
		protocol.draft_packet(&m, edit, {action=.Accept_Proof})
		testing.expect_value(t, draft_request(&d, &stack, &m), 0)
		testing.expect_value(t, draft_request(&d, &stack, &m), abi.DENIED)
		protocol.draft_packet(&m, admin, {action=.Proof}, []u8{3})
		testing.expect_value(t, draft_request(&d, &stack, &m), 0)
		testing.expect(t, d.proof_size == 1 && d.proof[0] == 2 && d.earlier_unknown == earlier)
		protocol.draft_packet(&m, edit, {action=.Resolved})
		testing.expect_value(t, draft_request(&d, &stack, &m), 0)
		testing.expect(t, d.proof_size == 0 && d.earlier_unknown == earlier)
		protocol.draft_packet(&m, edit, {action=.Accept_Proof})
		testing.expect_value(t, draft_request(&d, &stack, &m), abi.DENIED)
	}
}

@(test)
earlier_warning_belongs_to_the_seeded_draft :: proc(t: ^testing.T) {
	stack := Job_Stack{count=2}
	stack.jobs[1].role = .Editor
	d: Draft_Store
	m: abi.Message
	for earlier in ([]u8{1, 0}) {
		protocol.draft_packet(&m, protocol.DRAFT_EDIT, {action=.Seed, count=2, earlier=earlier}, []u8{'a'})
		testing.expect_value(t, draft_request(&d, &stack, &m), 0)
		testing.expect_value(t, draft_access(&d, 1), abi.NOT_FOUND)
		protocol.draft_packet(&m, protocol.DRAFT_EDIT, {action=.Seed, count=2, offset=1}, []u8{'b'})
		testing.expect_value(t, draft_request(&d, &stack, &m), 0)
		protocol.draft_packet(&m, protocol.DRAFT_EDIT, {action=.Read})
		testing.expect_value(t, draft_request(&d, &stack, &m), 0)
		h, text, ok := protocol.draft_body(&m)
		testing.expect(t, ok && string(text) == "ab" && h.earlier == earlier && d.proof_size == 0)
		protocol.draft_packet(&m, protocol.DRAFT_EDIT, {action=.Clear})
		testing.expect_value(t, draft_request(&d, &stack, &m), 0)
		testing.expect(t, d == {})
	}
}
