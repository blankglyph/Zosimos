package native

import "os:abi"
import "os:protocol"

// No service discovery. Reconnect only through this launch's original
// link. A replacement scene must invite the instance again.
Window :: struct {
	link, stream, document: int,
	instance: u64,
	requested: u32,
	sequence: u64,
	frame: int, // Positive while the writer is on loan.
	event: protocol.Window_Event,
}

window_endpoint :: proc "contextless" (w: ^Window, document: bool) -> int {
	if document && w.requested != protocol.WINDOW_READ && w.requested != protocol.WINDOW_EDIT { return abi.DENIED }
	m := message()
	m^ = {op=protocol.WINDOW_CONNECT,length=2,bytes={0=protocol.WINDOW_VERSION,1=u8(document)}}
	h := invoke(abi.SYS_CALL,w.link,0,abi.REPLY_HANDLE)
	if h <= 0 { return h }
	id: u64
	request: u32
	copy((cast(^[8]u8)&id)[:],m.bytes[:8])
	copy((cast(^[4]u8)&request)[:],m.bytes[8:12])
	expected := abi.REPLY_HANDLE if document else abi.REPLY_VALUE
	method := protocol.WINDOW_DOCUMENT if document else protocol.WINDOW_STREAM
	if m.length != 12 || id == 0 || w.instance != 0 && w.instance != id || request != w.requested ||
	   invoke(abi.SYS_ENDPOINT_INFO,h) != expected || m.op != u64(method) {
		close(h)
		return abi.DENIED
	}
	w.instance = id
	return h
}

connect_window :: proc "contextless" (w: ^Window, request: u32) -> int {
	if w.frame > 0 { return abi.BUSY }
	if w.link == 0 {
		w.requested = request
		if !protocol.window_request(request) { return abi.INVALID }
		w.link = handle(protocol.WINDOW_LINK)
		if w.link <= 0 || invoke(abi.SYS_ENDPOINT_INFO,w.link) != abi.REPLY_HANDLE ||
		   message().op != protocol.WINDOW_CONNECT { return abi.DENIED }
	}
	if w.stream > 0 { close(w.stream); w.stream = 0 }
	if w.document > 0 { close(w.document); w.document = 0 }
	for {
		rc := wait_any([]int{w.link})
		if rc <= 0 { return rc }
		stream := window_endpoint(w,false)
		if stream == abi.WOULD_BLOCK || stream == abi.INVALID { continue }
		if stream <= 0 { return stream }
		w.stream,w.event,w.sequence = stream,{},0
		return 0
	}
}

// Use after wait_events when a window shares its loop with other work.
// This is still a synchronous scene call. It never waits for a future event.
// Choose the same reply form on each read until reconnecting.
try_next_window :: proc "contextless" (w: ^Window, input: ^protocol.Window_Input = nil) -> int {
	if w.frame > 0 { return abi.BUSY }
	c := protocol.window_call(.Next_Input if input != nil else .Next,&w.event,0)
	c.instance = w.instance
	packet := transmute([size_of(c)]u8)c
	rc := request(w.stream,protocol.WINDOW_STREAM,string(packet[:]))
	if rc != 0 { return rc }
	m := message()
	n := size_of(protocol.Window_Batch) if input != nil else size_of(protocol.Window_Event)
	if m.length != u64(n) { return abi.INVALID }
	e: protocol.Window_Event
	copy((cast(^[size_of(e)]u8)&e)[:],m.bytes[:size_of(e)])
	if e.version != protocol.WINDOW_VERSION || e.instance != w.instance ||
	   e.proposal == 0 || e.epoch == 0 || w.event.epoch != 0 && e.epoch != w.event.epoch ||
	   e.count > len(e.keys) || e.click_at > e.count || e.click == 0 && e.click_at != 0 || e.active > 1 || e.interrupted > 1 || e.click > 1 ||
	   !protocol.client_size(e.size) || e.settled > w.sequence || e.presented > e.settled ||
	   e.active == 0 && (e.count != 0 || e.click != 0) { return abi.INVALID }
	if input != nil {
		d: protocol.Window_Input
		copy((cast(^[size_of(d)]u8)&d)[:],m.bytes[size_of(e):m.length])
		if !protocol.valid_window_input(&e,&d) { return abi.INVALID }
		input^ = d
	}
	w.event = e
	return 0
}

next_window :: proc "contextless" (w: ^Window, input: ^protocol.Window_Input = nil) -> int {
	if w.frame > 0 { return abi.BUSY }
	for {
		if rc := wait_any([]int{w.stream}); rc <= 0 { return rc }
		rc := try_next_window(w,input)
		if rc != abi.WOULD_BLOCK { return rc }
	}
}

// Only for the last successful Next. Recheck before dispatching its
// remaining keys or click after blocking. Never collect a later batch here.
resume_window_input :: proc "contextless" (w: ^Window) -> bool {
	c := protocol.window_call(.Resume,&w.event,w.event.close)
	packet := transmute([size_of(c)]u8)c
	return request(w.stream,protocol.WINDOW_STREAM,string(packet[:])) == 0 && message().length == 0
}

answer_close :: proc "contextless" (w: ^Window, accept: bool) -> int {
	if w.event.close == 0 { return abi.INVALID }
	c := protocol.window_call(.Close if accept else .Stay,&w.event,w.event.close)
	packet := transmute([size_of(c)]u8)c
	return request(w.stream,protocol.WINDOW_STREAM,string(packet[:]))
}

// Successful submission returns a positive handle. Wait for w.frame
// alongside independent work. The frame and input stream share a server,
// so finish the loan before reading that stream or touching the writer.
start_window_frame :: proc "contextless" (w: ^Window, offset,stride,limit: u64) -> int {
	if w.frame > 0 { return abi.BUSY }
	if w.sequence == max(u64) { return abi.NO_SPACE }
	p := protocol.Window_Submit{call=protocol.window_call(.Submit,&w.event,w.sequence+1),
	                           proposal=w.event.proposal,size=w.event.size,offset=offset,
	                           stride=stride,limit=limit,format=protocol.RGB24_SRGB,scale=1}
	m := message()
	m^ = {op=protocol.WINDOW_STREAM,length=size_of(p)}
	copy(m.bytes[:],(cast(^[size_of(p)]u8)&p)[:])
	ticket := invoke(abi.BUFFER_SUBMIT,w.stream)
	if ticket > 0 { w.frame = ticket }
	return ticket
}

// A replied submission releases this loan only. Presentation is separate.
// An abandoned loan can still have a reader. Never infer writable access
// from cancellation. Reacquire through BUFFER_SELF before painting.
finish_window_frame :: proc "contextless" (w: ^Window, cancel := false) -> int {
	if w.frame <= 0 { return abi.INVALID }
	result,rc := collect(w.frame,cancel)
	if rc == abi.WOULD_BLOCK { return rc }
	if rc != 0 { close(w.frame) }
	w.frame = 0
	if rc != 0 { return rc }
	if result.kind != .Replied { return abi.CLOSED }
	if result.value == 0 { w.sequence += 1 }
	return result.value
}

submit_window :: proc "contextless" (w: ^Window, offset,stride,limit: u64) -> int {
	ticket := start_window_frame(w,offset,stride,limit)
	if ticket <= 0 { return ticket }
	_,status := wait_events([]int{ticket})
	return finish_window_frame(w,status != 0)
}

// Pick up only the selection announced on this instance's current stream.
// The new endpoint is a value-only document, with no parent traversal.
selected_file :: proc "contextless" (w: ^Window) -> (protocol.Window_File,int) {
	if w.event.document == 0 { return {},abi.NOT_FOUND }
	if w.document <= 0 {
		w.document = window_endpoint(w,true)
		if w.document <= 0 { return {},w.document }
	}
	m := message()
	m^ = {op=protocol.WINDOW_DOCUMENT,length=8}
	copy(m.bytes[:],(cast(^[8]u8)&w.event.document)[:])
	h := invoke(abi.SYS_CALL,w.document,0,abi.REPLY_HANDLE)
	if h <= 0 { return {},h }
	q: protocol.Window_File
	if m.length == size_of(q) { copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:m.length]) }
	if q.version != protocol.WINDOW_VERSION || q.serial != w.event.document ||
	   q.instance != w.instance || q.epoch != w.event.epoch || q.volume == 0 ||
	   q.object <= 5 || q.revision == 0 || !protocol.window_access(w.requested,q.edit) ||
	   invoke(abi.SYS_ENDPOINT_INFO,h) != abi.REPLY_VALUE {
		close(h)
		return {},abi.INVALID
	}
	return q,h
}
// Optional window-v1 value preview. Older scenes reject the query.
// No candidate grant crosses the boundary until selected_file succeeds.
preview_request :: proc "contextless" (w: ^Window, action: protocol.Window_Action, serial: u64) -> int {
	c := protocol.window_call(action,&w.event,serial)
	packet := transmute([size_of(c)]u8)c
	return request(w.stream,protocol.WINDOW_STREAM,string(packet[:]))
}

enable_previews :: proc "contextless" (w: ^Window, checked: ^bool = nil) -> bool {
	ok := preview_request(w,.Preview,0) == protocol.PREVIEW_VERSION
	m := message()
	if checked != nil { checked^ = ok && m.length == 1 && m.bytes[0] == protocol.CHECKED_PICKUP }
	return ok
}

decline_file :: proc "contextless" (w: ^Window) {
	_ = preview_request(w,.Decline,w.event.document)
}

inspect_file :: proc "contextless" (w: ^Window, v: ^protocol.Window_Preview) -> int {
	if w.event.document == 0 { return abi.NOT_FOUND }
	if rc := preview_request(w,.Preview,w.event.document); rc != 0 { return rc }
	m := message()
	if m.length != size_of(v^) { return abi.INVALID }
	copy((cast(^[size_of(v^)]u8)v)[:],m.bytes[:m.length])
	q := &v.file
	if v.version != protocol.PREVIEW_VERSION || q.version != protocol.WINDOW_VERSION ||
	   q.serial != w.event.document || q.instance != w.instance || q.epoch != w.event.epoch ||
	   q.object <= 5 || q.volume == 0 || q.revision == 0 || !protocol.window_access(w.requested,q.edit) {
		return abi.INVALID
	}
	return 0
}
