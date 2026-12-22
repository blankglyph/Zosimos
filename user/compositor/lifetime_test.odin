#+build !freestanding
package compositor

import "core:testing"

@(test)
close_preserves_new_edits_and_drains_retired_reads :: proc(t: ^testing.T) {
	testing.expect(t, probe_close({7,8}))
	key := Window_Key{2,1,3}
	w := start_lifetime(key,.Document)
	b := Window_Bindings{key=key}
	request, send := request_close(&w)
	save := Probe_Save{request,4}
	testing.expect(t, send && saved_close(save,4,.Failed) == .Keep && saved_close(save,4,.Unknown) == .Keep)
	testing.expect(t, resolve_close(&w,&b,key.owner,request,.Keep))
	next, fresh := request_close(&w)
	// Cancelling the first prompt did not cancel that save. Even
	// success for the current draft cannot answer the new prompt.
	testing.expect(t, fresh && !resolve_close(&w,&b,key.owner,save.request,saved_close(save,4,.Saved)))
	testing.expect(t, w.pending && resolve_close(&w,&b,key.owner,next,.Keep) && can_submit(&w,key))
}

@(test)
close_matches_owner_window_and_controller :: proc(t: ^testing.T) {
	key := Window_Key{1,3,5}
	w := start_lifetime(key,.Document)
	b := Window_Bindings{key=key}
	request, send := request_close(&w)
	testing.expect(t, send && !resolve_close(&w,&b,9,request,.Accepted))
	for other in ([]Window_Key{{2,3,5},{1,4,5},{1,3,6}}) {
		sibling := start_lifetime(other,.Document)
		bindings := Window_Bindings{key=other}
		reply, fresh := request_close(&sibling)
		testing.expect(t, fresh && reply.serial == request.serial)
		testing.expect(t, !resolve_close(&sibling,&bindings,key.owner,request,.Accepted))
		testing.expect(t, !resolve_close(&w,&bindings,key.owner,request,.Accepted))
		testing.expect(t, !resolve_close(&w,&b,key.owner,reply,.Accepted))
		testing.expect(t, can_submit(&sibling,other) && sibling.pending && w.pending)
	}
	// Replacing only the painter leaves the original prompt outstanding.
	b.frame = {}
	again, resend := request_close(&w)
	testing.expect(t, !resend && request == again)
	testing.expect(t, !resolve_close(&w,&b,key.owner,request,.Detached))
	testing.expect(t, resolve_close(&w,&b,key.owner,request,.Accepted))
	testing.expect(t, !resolve_close(&w,&b,key.owner,request,.Accepted) && !restore_window(&w,key))
}

@(test)
hide_a_stalled_owner_without_ending_the_window :: proc(t: ^testing.T) {
	key := Window_Key{1,2,3}
	w := start_lifetime(key,.Document)
	b := Window_Bindings{key=key}
	testing.expect(t, bind_events(&b.inbox,.Keys,1))
	g, ok := start_geometry(key.window,4,{120,80},{1,1,32,24})
	testing.expect(t, ok && preview_geometry(&g,{2,2,32,24},false))
	change, sent := next_geometry(&g,{1,true,true})
	b.geometry = g
	b.frame = {phase=.Writing,sequence=1,activation=1}
	req, fresh := request_close(&w)
	testing.expect(t, sent && fresh && suspend_window(&w,&b))
	again, repeat := request_close(&w)
	testing.expect(t, !repeat && again == req && w.pending && !can_submit(&w,key))
	testing.expect(t, !b.inbox.queues[.Keys].active && b.frame.phase == .Free && b.geometry.revoked)
	testing.expect(t, restore_window(&w,key) && can_submit(&w,key) && !bind_events(&b.inbox,.Keys,1))
	testing.expect(t, !stage_geometry(&b.geometry,change,{32,24},{4,1,{1,2,3}}))
	testing.expect(t, reject_geometry(&b.geometry,change) && bind_events(&b.inbox,.Keys,2))
	// Even an ordinary unsubmitted paint cannot publish after hiding.
	b.frame = {phase=.Writing,sequence=2}
	testing.expect(t, suspend_window(&w,&b) && b.frame.phase == .Free)
	testing.expect(t, resolve_close(&w,&b,key.owner,req,.Accepted))
	testing.expect(t, !restore_window(&w,key))
}

@(test)
detach_needs_session_commit_and_a_fresh_window_on_reopen :: proc(t: ^testing.T) {
	windows: Grid_Windows
	key := Window_Key{1,3,bind_window(&windows,0)}
	w := start_lifetime(key,.Detach)
	b := Window_Bindings{key=key}
	request, fresh := request_close(&w)
	testing.expect(t, fresh && request.kind == .Detach && !resolve_close(&w,&b,key.owner,request,.Accepted))
	testing.expect(t, resolve_close(&w,&b,key.owner,request,.Detached))
	windows.ids[0] = 0
	key.window = bind_window(&windows,0)
	w = start_lifetime(key,.Detach)
	b.key = key
	next, sent := request_close(&w)
	testing.expect(t, sent && next != request && !resolve_close(&w,&b,key.owner,request,.Detached))
	testing.expect(t, retire_window(&w,&b) && !resolve_close(&w,&b,key.owner,next,.Detached))
}

@(test)
close_never_recycles_an_exhausted_request :: proc(t: ^testing.T) {
	empty := start_lifetime({1,0,1},.Document)
	invalid, sent := request_close(&empty)
	testing.expect(t, invalid == {} && !sent)
	w := start_lifetime({1,2,3},.Document)
	b := Window_Bindings{key=w.key}
	w.serial = max(u64)-1
	last, fresh := request_close(&w)
	again, repeat := request_close(&w)
	testing.expect(t, fresh && !repeat && last == again && last.serial == max(u64))
	testing.expect(t, resolve_close(&w,&b,w.key.owner,last,.Keep))
	none, retried := request_close(&w)
	testing.expect(t, !retried && none == {} && !w.pending && can_submit(&w,w.key))
}
