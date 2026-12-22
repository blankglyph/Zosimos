package compositor

import "os:protocol"

// Stand in for the document owner. Only the owner knows the edited
// revision and the outcome of the exact save. A late result must still
// carry its original close request, even if another prompt has opened.
Probe_Save :: struct {
	request: Close_Request,
	revision: u64,
}

saved_close :: proc "contextless" (save: Probe_Save, current: u64,
                                  outcome: enum { Unknown, Failed, Saved }) -> Close_Result {
	if save.request.kind == .Document && outcome == .Saved && save.revision == current { return .Accepted }
	return .Keep
}

// Exercise the handoff with a synthetic document in the routing guest.
// Keep its last read live through close, as when a renderer is stalled.
probe_close :: proc "contextless" (route: Pointer_Route) -> bool {
	key := Window_Key{1,2,route.window}
	w := start_lifetime(key,.Document)
	b := Window_Bindings{key=key}
	binding := Pointer_Binding{route,1}
	if !bind_events(&b.inbox,.Keys,route.generation) ||
	   !arm_pointer(&b.pointer,&b.inbox,binding,false,true,true) { return false }
	hit := Pointer_Hit{window=route.window,mapping=1}
	if boundary_press(&b.pointer,&b.inbox,binding,1,hit,route.window,true) != .Ignore ||
	   b.pointer.phase != .Captured { return false }
	order: Event_Order
	copied: [1]Input_Event
	if admit_event(&order,&b.inbox,{kind=.Key_Down,code=42,generation=route.generation,time_ns=1}) != .Queued ||
	   read_events(&b.inbox,copied[:]) != 1 { return false }

	request, send := request_close(&w)
	again, repeat := request_close(&w)
	save := Probe_Save{request,7}
	if !send || repeat || request != again ||
	   !resolve_close(&w,&b,key.owner,request,saved_close(save,8,.Saved)) ||
	   !can_submit(&w,key) || !event_current(&b.inbox,copied[0]) { return false }

	// On the next request, a previous approval cannot close this draft.
	next, fresh := request_close(&w)
	if !fresh || resolve_close(&w,&b,key.owner,request,.Accepted) { return false }
	lease: protocol.Frame_Lease
	image, ok := protocol.begin_frame_write(&lease,1,9)
	if !ok || !protocol.submit_frame(&lease,image) ||
	   !protocol.accept_frame(&lease,image,[]int{3}) { return false }
	b.frame = {phase=.Presenting,sequence=1,activation=route.generation}
	if !resolve_close(&w,&b,key.owner,next,saved_close({next,8},8,.Saved)) ||
	   can_submit(&w,key) || event_current(&b.inbox,copied[0]) ||
	   b.pointer.phase != .Suspended || b.frame.activation != 0 || b.frame.phase != .Presenting ||
	   protocol.collect_frame_release(&lease,image) { return false }
	output := Frame_Output{&b.frame,1}
	activation, done := acknowledge_display(&output,&b.frame,1)
	return done && activation == 0 && protocol.finish_frame_read(&lease,image,3) &&
	       protocol.collect_frame_release(&lease,image)
}
