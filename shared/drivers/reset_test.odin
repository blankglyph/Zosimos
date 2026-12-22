#+build !freestanding
package drivers

import "core:testing"
import "os:abi"

// Synthetic impact list. A network failure would also interrupt an SSD.
// The keyboard is outside this operation. No platform reset is performed.
reset_fixture :: proc() -> Reset_Scope {
	s := Reset_Scope{target=11, method=2, revision=1, count=2}
	s.peers[0] = {11, 21, 31, true}
	s.peers[1] = {12, 22, 32, false}
	return s
}

settle_all :: proc(r: ^Reset_Review, attempt: u64) -> bool {
	for peer in r.scope.peers[:r.scope.count] {
		if settle_reset_peer(r, attempt, peer) { return true }
	}
	return false
}

@(test)
reset_cancel_accounts_for_unanswered_preparations :: proc(t: ^testing.T) {
	s := reset_fixture()
	r: Reset_Review
	id := begin_reset(&r, &s, 0, 20)
	cancel_reset(&r, id)
	testing.expect(t, !settle_reset_peer(&r, id, s.peers[0]))
	reset_reply(&r, id, s.peers[1], .Held, 4) // Crossed with cancellation.
	testing.expect(t, r.held == 0 && r.phase == .Cancelled)
	testing.expect(t, !settle_reset_peer(&r, id, s.peers[0]))
	testing.expect(t, !settle_reset_peer(&r, id-1, s.peers[1]))
	testing.expect(t, begin_reset(&r, &s, 5, 10) == 0)
	testing.expect(t, settle_reset_peer(&r, id, s.peers[1]))
	testing.expect(t, begin_reset(&r, &s, 6, 12) == id+1)
	cancel_reset(&r, id)
	testing.expect(t, r.phase == .Preparing)
}

@(test)
reset_requires_both_held_storage_and_independent_containment :: proc(t: ^testing.T) {
	s := reset_fixture()
	r: Reset_Review
	id := begin_reset(&r, &s, 10, 100)
	testing.expect(t, id != 0 && begin_reset(&r, &s, 11, 99) == 0)
	reset_reply(&r, id, s.peers[0], .Held, 15) // No self-certification.
	reset_reply(&r, id, {13,23,33,false}, .Held, 16)
	testing.expect(t, r.held == 0 && !issue_reset(&r, id, &s, {0,1,true}, 17))
	reset_reply(&r, id, s.peers[1], .Held, 18)
	reset_reply(&r, id, s.peers[1], .Held, 19)
	testing.expect(t, r.held == 2 && !issue_reset(&r, id, &s, {2,0,true}, 20))
	testing.expect(t, issue_reset(&r, id, &s, {2,1,true}, 21))
	testing.expect(t, !issue_reset(&r, id, &s, {2,1,true}, 22) && !settle_all(&r, id))
	finish_reset(&r, id, true, 23)
	testing.expect(t, r.phase == .Retiring && begin_reset(&r, &s, 24, 100) == 0)
	testing.expect(t, settle_all(&r, id) && !settle_all(&r, id))
}

@(test)
reset_veto_unwinds_without_admitting_old_replies :: proc(t: ^testing.T) {
	s := reset_fixture()
	s.count = 3
	s.peers[2] = {14,24,34,false}
	r: Reset_Review
	for reply in ([]Reset_Reply{.Refused, .Unknown_Write}) {
		id := begin_reset(&r, &s, 10, 20)
		reset_reply(&r, id, s.peers[2], .Held, 11)
		reset_reply(&r, id, s.peers[1], reply, 12)
		testing.expect(t, r.phase == .Cancelled && r.held == 4)
		testing.expect(t, !issue_reset(&r, id, &s, {4,1,true}, 13) && settle_all(&r, id))
	}
	next := begin_reset(&r, &s, 25, 50)
	reset_reply(&r, next-1, s.peers[1], .Held, 26)
	finish_reset(&r, next-1, false, 28)
	testing.expect(t, next == 3 && r.held == 0 && r.phase == .Preparing)
	expire_reset(&r, 50)
	testing.expect(t, r.phase == .Cancelled && settle_all(&r, next))
}

@(test)
reset_rechecks_scope_and_safe_point_before_issue :: proc(t: ^testing.T) {
	for i in 0..<10 {
		s := reset_fixture()
		r: Reset_Review
		id := begin_reset(&r, &s, 10, 100)
		reset_reply(&r, id, s.peers[1], .Held, 13)
		proof := Reset_Check{2,1,true}
		switch i {
		case 0: s.target += 1
		case 1: s.method += 1
		case 2: s.revision += 1
		case 3: s.peers[1].function += 1
		case 4: s.peers[1].owner += 1
		case 5: s.peers[1].grant += 1
		case 6: s.peers[1].failed = true
		case 7: s.count = 1
		case 8: proof.held = 0
		case 9: proof.effects_resolved = false
		}
		testing.expect(t, !issue_reset(&r, id, &s, proof, 15))
		testing.expect(t, r.phase == .Cancelled && r.held == 2 && settle_all(&r, id))
	}
}

@(test)
reset_timeouts_before_and_after_issue_are_different :: proc(t: ^testing.T) {
	for i in 0..<5 {
		s := reset_fixture()
		r: Reset_Review
		id := begin_reset(&r, &s, 10, 20)
		reset_reply(&r, id, s.peers[1], .Held, 12)
		if i < 2 {
			testing.expect(t, !issue_reset(&r, id, &s, {2,1,true}, 20 if i == 0 else 9))
			testing.expect(t, r.phase == .Cancelled && settle_all(&r, id))
			continue
		}
		testing.expect(t, issue_reset(&r, id, &s, {2,1,true}, 13))
		if i == 2 { expire_reset(&r, 20) }
		if i == 3 { finish_reset(&r, id, false, 14) }
		finish_reset(&r, id, true, 21)
		testing.expect(t, r.phase == .Uncertain && !settle_all(&r, id))
		testing.expect(t, begin_reset(&r, &s, 25, 50) == 0 && !issue_reset(&r, id, &s, {2,1,true}, 26))
	}
}

@(test)
reset_rejects_incomplete_ambiguous_or_exhausted_scope :: proc(t: ^testing.T) {
	for i in 0..<9 {
		s := reset_fixture()
		r: Reset_Review
		switch i {
		case 0: s.count = 1
		case 1: s.count = len(s.peers)+1
		case 2: s.target = 99
		case 3: s.method = 0
		case 4: s.revision = 0
		case 5: s.peers[1].function = s.target
		case 6: s.peers[1].owner = 0
		case 7: s.peers[1].grant = 0
		case 8: r.attempt = max(u64)
		}
		testing.expect(t, begin_reset(&r, &s, 5, 10) == 0 && r.phase == .Idle)
	}
}

@(test)
reset_requires_the_last_participant_at_capacity :: proc(t: ^testing.T) {
	s := reset_fixture()
	s.count = len(s.peers)
	for i in 2..<s.count {
		s.peers[i] = {abi.PCI_Lifetime(11+i), u64(21+i), u64(31+i), false}
	}
	r: Reset_Review
	id := begin_reset(&r, &s, 1, 20)
	testing.expect(t, id != 0)
	for peer in s.peers[1:s.count-1] { reset_reply(&r, id, peer, .Held, 2) }
	testing.expect(t, !issue_reset(&r, id, &s, {r.held,1,true}, 3))
	reset_reply(&r, id, s.peers[s.count-1], .Held, 4)
	testing.expect(t, issue_reset(&r, id, &s, {0xfffe,1,true}, 5))
	finish_reset(&r, id, true, 6)
	for peer in s.peers[:s.count-1] { testing.expect(t, !settle_reset_peer(&r, id, peer)) }
	testing.expect(t, settle_reset_peer(&r, id, s.peers[s.count-1]) && r.phase == .Idle)
}
