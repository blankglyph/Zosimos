#+build !freestanding
package storage

import "core:testing"
import "os:abi"

@(test)
replacement_stages_only_complete_payloads :: proc(t: ^testing.T) {
	data: [CHUNK*2+1]u8
	for &b, i in data { b = u8(i%251) }
	for size in ([]int{0, 1, CHUNK, CHUNK+1, len(data)}) {
		s := replacement(1, 7, string(data[:size]), 99)
		testing.expect(t, s.packet == Header{action=.Begin, revision=7, token=99, length=u64(size)})
		at := 0
		for next_part(&s, {}, 0) {
			if s.packet.action == .Commit { break }
			end := min(size, at+CHUNK)
			testing.expect(t, s.packet.action == .Write && s.packet.offset == u64(at))
			testing.expect_value(t, s.part, string(data[at:end]))
			at = end
		}
		testing.expect(t, at == size && s.packet.action == .Commit && s.part == "")
		testing.expect(t, !next_part(&s, {revision=8}, 0) && s.info.revision == 8)
	}
	s := replacement(1, 1, "note", 0)
	testing.expect(t, next_part(&s, {}, 0) && s.packet.action == .Write)
	testing.expect(t, next_part(&s, {}, IO) && s.packet.action == .Discard && s.part == "")
	testing.expect(t, !next_part(&s, {}, abi.CLOSED) && s.status == IO)
}

@(test)
replacement_reports_uncertainty_only_at_publication :: proc(t: ^testing.T) {
	s := replacement(1, 7, "test", 0)
	m: abi.Message
	_, code := replacement_reply(&s, {.Unknown, abi.CLOSED}, &m)
	testing.expect_value(t, code, abi.CLOSED)
	s.packet = {action=.Commit}
	_, code = replacement_reply(&s, {.Unknown, abi.CLOSED}, &m)
	testing.expect_value(t, code, UNCERTAIN)
	_, code = replacement_reply(&s, {.Rejected, abi.CANCELLED}, &m)
	testing.expect_value(t, code, abi.CANCELLED)
	_, code = replacement_reply(&s, {.Replied, CONFLICT}, &m)
	testing.expect_value(t, code, CONFLICT)
	h := Header{action=.Commit, id=2, revision=8, length=4}
	for invalid in ([]Header{{}, {action=.Write}, {action=.Commit, id=2, revision=7, length=4},
	                          {action=.Commit, id=2, revision=8, length=3}, {action=.Commit, revision=8, length=4}}) {
		encode(&m, invalid)
		_, code = replacement_reply(&s, {.Replied, 0}, &m)
		testing.expect_value(t, code, UNCERTAIN)
	}
	encode(&m, h)
	info, status := replacement_reply(&s, {.Replied, 0}, &m)
	testing.expect(t, status == 0 && info.revision == 8)
}

@(test)
selected_publication_requires_the_receipt_and_never_replays :: proc(t: ^testing.T) {
	begin := Header{action=.Begin_Save, durable=1, offset=3, length=4, revision=7, id=8, volume=9, token=SAVE_TOKEN|10}
	ack := Header{action=.Commit, durable=1, writable=1, length=4, revision=8, id=8, volume=9, token=SAVE_TOKEN|10}
	first := Selected_Save{tx=replacement(1,7,"test",0),object=8,volume=9}
	first.tx.packet.action = .Begin_Save
	for i in 0..<9 {
		s := first
		bad := begin
		switch i {
		case 0: bad.volume += 1
		case 1: bad.id += 1
		case 2: bad.revision += 1
		case 3: bad.length -= 1
		case 4: bad.token = 0
		case 5: bad.offset = 0
		case 6: bad.durable = 0
		case 7: bad.directory = 1
		case 8: bad.writable = 1
		}
		testing.expect(t,selected_part(&s,bad,0) && s.tx.packet.action == .Discard)
		testing.expect(t,!selected_part(&s,{},0) && s.tx.status == abi.INVALID && !selected_saved(&s))
	}
	testing.expect(t,selected_part(&first,begin,0) && first.tx.packet.action == .Write && first.tx.part == "test")
	testing.expect(t,selected_part(&first,{},0) && first.tx.packet.action == .Commit)
	s := first
	testing.expect(t,!selected_part(&s,ack,0) && selected_saved(&s))
	s = first
	testing.expect(t,!selected_part(&s,{},CONFLICT) && s.tx.status == CONFLICT && !selected_saved(&s))
	check := begin
	check.action = .Recover_Save
	for i in 0..<8 {
		s = first
		bad := ack
		switch i {
		case 0: bad.volume += 1
		case 1: bad.id += 1
		case 2: bad.revision += 1
		case 3: bad.length -= 1
		case 4: bad.token += 1
		case 5: bad.durable = 0
		case 6: bad.directory = 1
		case 7: bad.writable = 0
		}
		testing.expect(t,selected_part(&s,bad,0) && s.tx.packet == check && !selected_saved(&s))
		bad.action = .Recover_Save
		testing.expect(t,!selected_part(&s,bad,0) && s.tx.status == UNCERTAIN && !selected_saved(&s))
	}
	s = first
	testing.expect(t,selected_part(&s,{},UNCERTAIN) && s.tx.packet == check && s.tx.part == "")
	lost := s
	testing.expect(t,!selected_part(&lost,{},abi.CLOSED) && lost.tx.status == UNCERTAIN && !selected_saved(&lost))
	ack.action = .Recover_Save
	testing.expect(t,!selected_part(&s,ack,0) && selected_saved(&s))
}

@(test)
new_selection_can_confirm_once_without_creating_a_second_file :: proc(t: ^testing.T) {
	parent :: PROJECTS+1
	begin := Header{action=.Begin_Save,durable=1,offset=parent,length=4,id=parent,volume=9,token=SAVE_TOKEN|10}
	s := Selected_Save{tx=replacement(1,0,"test",0),object=parent,volume=9}
	s.tx.packet.action = .Begin_Save
	wrong := begin
	wrong.offset += 1
	testing.expect(t,!valid_receipt(&s,wrong))
	testing.expect(t,selected_part(&s,begin,0) && s.tx.packet.action == .Write)
	testing.expect(t,selected_part(&s,{},0) && s.tx.packet.action == .Commit)
	testing.expect(t,selected_part(&s,{},UNCERTAIN) && s.tx.packet.action == .Recover_Save)
	ack := Header{action=.Recover_Save,durable=1,writable=1,length=4,revision=1,id=8,volume=9,token=SAVE_TOKEN|10}
	for i in 0..<5 {
		next,bad := s,ack
		switch i {
		case 0: bad.id = parent
		case 1: bad.revision += 1
		case 2: bad.token += 1
		case 3: bad.volume += 1
		case 4: bad.length += 1
		}
		testing.expect(t,!selected_part(&next,bad,0) && next.tx.status == UNCERTAIN && !selected_saved(&next))
	}
	testing.expect(t,!selected_part(&s,ack,0) && selected_saved(&s))
}
