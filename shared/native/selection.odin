package native

import "os:abi"
import "os:protocol"

Selection :: struct {
	instance,epoch,ticket: u64,
}

current_selection :: proc "contextless" (w: ^Window, q: Selection) -> bool {
	return q.ticket != 0 && w.instance == q.instance && w.event.epoch == q.epoch
}

// Start once during command dispatch. Selection progress wakes the window
// stream alongside ordinary input, even while another operation owns the
// app's second request. No polling loop or extra request slot.
choose_file :: proc "contextless" (w: ^Window, kind: protocol.Selection_Kind) -> (Selection,int) {
	if kind != .Open && kind != .Save_As { return {},abi.INVALID }
	h := preview_request(w,.Choose_Save_As if kind == .Save_As else .Choose_Open,protocol.SELECTION_API)
	if h <= 0 { return {},abi.INVALID if h == 0 else h }
	return {w.instance,w.event.epoch,u64(h)},0
}

cancel_selection :: proc "contextless" (w: ^Window, id: Selection) -> int {
	if !current_selection(w,id) { return abi.CANCELLED }
	return preview_request(w,.Choose_Cancel,id.ticket)
}

selection_result :: proc "contextless" (w: ^Window,id: Selection,r: ^protocol.Selection_Result) -> int {
	if !current_selection(w,id) { return abi.CANCELLED }
	if rc := preview_request(w,.Choose_Result,id.ticket); rc != 0 { return rc }
	m := message()
	if m.length != size_of(r^) { return abi.INVALID }
	copy((cast(^[size_of(r^)]u8)r)[:],m.bytes[:m.length])
	if r.version != protocol.SELECTION_API || r.ticket != id.ticket ||
	   r.file.instance != w.instance || r.file.epoch != w.event.epoch { return abi.CANCELLED }
	if r.state == .Failed && r.status < 0 { return int(r.status) }
	if r.state != .Ready || r.length == 0 { return abi.INVALID }
	return 0
}

proposal_name :: proc "contextless" (w: ^Window,r: ^protocol.Selection_Result) -> bool {
	if preview_request(w,.Choose_Name,w.event.document) != 0 { return false }
	m := message()
	if m.length != size_of(r^) { return false }
	copy((cast(^[size_of(r^)]u8)r)[:],m.bytes[:m.length])
	return r.version == protocol.SELECTION_API && r.file.instance == w.instance &&
	       r.file.epoch == w.event.epoch && r.file.serial == w.event.document &&
	       r.length > 0
}

// A pending creator is write-once. Pass the confirmed receipt object
// only after the initial publication to adopt the durable edit grant.
destination :: proc "contextless" (w: ^Window, id: Selection, published: u64 = 0) -> int {
	if !current_selection(w,id) { return abi.CANCELLED }
	if published != 0 && published <= 5 { return abi.INVALID }
	if w.document <= 0 {
		w.document = window_endpoint(w,true)
		if w.document <= 0 { return w.document }
	}
	q := protocol.Destination_Call{id.instance,id.epoch,id.ticket,published}
	m := message()
	m^ = {op=protocol.WINDOW_DOCUMENT,length=size_of(q)}
	copy(m.bytes[:],(cast(^[size_of(q)]u8)&q)[:])
	h := invoke(abi.SYS_CALL,w.document,0,abi.REPLY_HANDLE)
	if h > 0 && invoke(abi.SYS_ENDPOINT_INFO,h) != abi.REPLY_VALUE { close(h); return abi.INVALID }
	return h
}

clear_document :: proc "contextless" (w: ^Window) -> int {
	return preview_request(w,.Choose_Clear,w.event.document)
}
