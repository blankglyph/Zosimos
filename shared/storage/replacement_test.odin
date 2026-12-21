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
