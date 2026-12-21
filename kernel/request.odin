package kernel

import "os:abi"

// One outstanding submission per task. Neither the message nor a returned
// capability is accessible to user code until the matching collection.
Request :: struct {
	peer: ^Task,
	endpoint, guard, ticket: u64,
	reply_slot: int,
	message: abi.Message,
	result: abi.Request_Result,
}

request_busy :: proc "contextless" (r: ^Request) -> bool {
	return r.peer != nil || r.result.kind != .None
}

submit :: proc "contextless" (client: ^Task, endpoint, expected, guard: u64) -> int {
	r := &client.request
	if request_busy(r) { return abi.BUSY }
	source := resolve(client, endpoint)
	if rc := check_endpoint(source); rc != 0 { return rc }
	if guard != 0 {
		if rc := check_endpoint(resolve(client, guard)); rc != 0 { return abi.CANCELLED if rc == abi.CLOSED else rc }
	}
	if expected != abi.REPLY_HANDLE && expected != abi.REPLY_VALUE { return abi.INVALID }
	if source.target == client || source.reply_cap != (expected == abi.REPLY_HANDLE) ||
	   source.op != message(client).op { return abi.DENIED }
	if message(client).length > len(abi.Payload) { return abi.INVALID }
	slot := empty_slot(client)
	if slot < 0 { return slot }
	client.caps[slot] = Cap{kind=.Request}
	if source.reply_cap {
		dest := empty_slot(client)
		if dest < 0 { client.caps[slot] = {}; return dest }
		r.reply_slot = dest
	}
	r.endpoint, r.guard, r.peer, r.message = endpoint, guard, source.target, message(client)^
	if r.peer.state == .Receiving {
		deliver(r.peer, client)
	} else {
		r.ticket = next_ticket(r.peer, tasks[:])
	}
	return handle_at(client, u64(slot))
}

finish_request :: proc "contextless" (r: ^Request, kind: abi.Request_Kind, value: int) {
	when abi.BULK { finish_loan(r, kind) }
	r.result = {kind, value}
	r.peer, r.ticket = nil, 0
}

// Before delivery, removal prevents acceptance. Afterwards detach the
// exact reply obligation before the caller can submit or reuse the slot.
cancel_request :: proc "contextless" (owner: ^Task, status: int) {
	r := &owner.request
	if r.peer == nil { return }
	if r.ticket != 0 {
		finish_request(r, .Rejected, status)
	} else {
		r.peer.caller, r.peer.abandoned = nil, true
		finish_request(r, .Unknown, status)
	}
}

check_request :: proc "contextless" (owner: ^Task) {
	r := &owner.request
	if r.peer == nil { return }
	if r.guard != 0 && lookup(owner, r.guard).kind != .Endpoint {
		cancel_request(owner, abi.CANCELLED)
	} else if r.ticket != 0 && lookup(owner, r.endpoint).kind != .Endpoint {
		cancel_request(owner, abi.CLOSED)
	}
}

request_result :: proc "contextless" (task: ^Task) -> ^abi.Request_Result {
	return cast(^abi.Request_Result)uintptr(buffer(task) + abi.REQUEST_RESULT_OFFSET)
}

collect_request :: proc "contextless" (owner: ^Task, handle: u64, cancel: u64) -> int {
	if lookup(owner, handle).kind != .Request { return abi.DENIED }
	if cancel > 1 { return abi.INVALID }
	if cancel == 1 { cancel_request(owner, abi.CANCELLED) }
	r := &owner.request
	if r.result.kind == .None { return abi.WOULD_BLOCK }
	if r.result.kind == .Replied { message(owner)^ = r.message }
	request_result(owner)^ = r.result
	r^ = {}
	clear_handle(owner, abi.slot_of(handle))
	return 0
}

drop_request :: proc "contextless" (task: ^Task, request_slot: u64) {
	cancel_request(task, abi.CANCELLED)
	slot := task.request.reply_slot
	task.request = {}
	if slot > 0 && task.caps[slot].kind != .Empty {
		release_slot(task, u64(slot))
	}
	clear_handle(task, request_slot)
}
