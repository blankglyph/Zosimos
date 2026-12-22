package kernel

import "os:abi"

// One guaranteed record per task and at most one borrowed record.
// The saved message and returned capability remain private until collection.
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

// The kernel serializes admission, completion and reclamation. The last
// two loan records are unavailable to ordinary unreserved clients. A
// primary request, collection and cancellation never use this pool.
EXTRA_REQUESTS :: 8
PROTECTED_REQUESTS :: 2
request_pool: [EXTRA_REQUESTS]Request

request_record :: proc "contextless" (task: ^Task, cap: Cap) -> ^Request {
	return task.extra if cap.op == 1 else &task.request
}

pending_request :: proc "contextless" (client, server: ^Task) -> ^Request {
	if client.request.peer == server && client.request.result.kind == .None { return &client.request }
	if r := client.extra; r != nil && r.peer == server && r.result.kind == .None { return r }
	return nil
}

reserved_reply :: proc "contextless" (task: ^Task, slot: u64) -> bool {
	return slot == u64(task.request.reply_slot) ||
	       task.extra != nil && slot == u64(task.extra.reply_slot)
}

available_request :: proc "contextless" (client: ^Task) -> ^Request {
	if !request_busy(&client.request) { return &client.request }
	if client.extra != nil { return nil }
	limit := EXTRA_REQUESTS
	if client.space.reservation == nil && client != &tasks[0] { limit -= PROTECTED_REQUESTS }
	for &r in request_pool[:limit] {
		if !request_busy(&r) { return &r }
	}
	return nil
}

submit :: proc "contextless" (client: ^Task, endpoint, expected, guard: u64) -> int {
	return submit_request(client, endpoint, expected, guard, false)
}

submit_request :: proc "contextless" (client: ^Task, endpoint, expected, guard: u64, $bulk: bool) -> int {
	source := resolve(client, endpoint)
	if rc := check_endpoint(source); rc != 0 { return rc }
	// Keep one submission per server through collection, including aliases.
	if client.request.peer == source.target || client.extra != nil && client.extra.peer == source.target {
		return abi.BUSY
	}
	if guard != 0 {
		if rc := check_endpoint(resolve(client, guard)); rc != 0 { return abi.CANCELLED if rc == abi.CLOSED else rc }
	}
	if expected != abi.REPLY_HANDLE && expected != abi.REPLY_VALUE { return abi.INVALID }
	if source.target == client || source.reply_cap != (expected == abi.REPLY_HANDLE) ||
	   source.op != message(client).op { return abi.DENIED }
	if message(client).length > len(abi.Payload) { return abi.INVALID }
	r := available_request(client)
	if r == nil { return abi.NO_SPACE }
	slot := empty_slot(client)
	if slot < 0 { return slot }
	client.caps[slot] = Cap{kind=.Request, op=u64(r != &client.request)}
	if source.reply_cap {
		dest := empty_slot(client)
		if dest < 0 { client.caps[slot] = {}; return dest }
		r.reply_slot = dest
	}
	when abi.BULK && bulk {
		if rc := begin_loan(client, r); rc < 0 {
			client.caps[slot] = {}
			return rc
		}
	}
	if r != &client.request { client.extra = r }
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
	r.ticket = 0
}

// Before delivery, removal prevents acceptance. Afterwards detach the
// exact reply obligation before the caller can submit or reuse the slot.
cancel_request :: proc "contextless" (r: ^Request, status: int) {
	if r.peer == nil || r.result.kind != .None { return }
	if r.ticket != 0 {
		finish_request(r, .Rejected, status)
	} else {
		r.peer.caller, r.peer.abandoned = nil, true
		finish_request(r, .Unknown, status)
	}
}

check_request :: proc "contextless" (owner: ^Task) {
	for r in ([2]^Request{&owner.request,owner.extra}) {
		if r == nil || r.peer == nil || r.result.kind != .None { continue }
		if r.guard != 0 && lookup(owner, r.guard).kind != .Endpoint {
			cancel_request(r, abi.CANCELLED)
		} else if r.ticket != 0 && lookup(owner, r.endpoint).kind != .Endpoint {
			cancel_request(r, abi.CLOSED)
		}
	}
}

release_request :: proc "contextless" (owner: ^Task, r: ^Request) {
	if owner.extra == r { owner.extra = nil }
	r^ = {}
}

request_result :: proc "contextless" (task: ^Task) -> ^abi.Request_Result {
	return cast(^abi.Request_Result)uintptr(buffer(task) + abi.REQUEST_RESULT_OFFSET)
}

collect_request :: proc "contextless" (owner: ^Task, handle: u64, cancel: u64) -> int {
	cap := lookup(owner, handle)
	if cap.kind != .Request { return abi.DENIED }
	if cancel > 1 { return abi.INVALID }
	r := request_record(owner, cap)
	if cancel == 1 { cancel_request(r, abi.CANCELLED) }
	if r.result.kind == .None { return abi.WOULD_BLOCK }
	if r.result.kind == .Replied { message(owner)^ = r.message }
	request_result(owner)^ = r.result
	release_request(owner, r)
	clear_handle(owner, abi.slot_of(handle))
	return 0
}

drop_request :: proc "contextless" (task: ^Task, request_slot: u64) {
	r := request_record(task, task.caps[request_slot])
	cancel_request(r, abi.CANCELLED)
	slot := r.reply_slot
	release_request(task, r)
	if slot > 0 && task.caps[slot].kind != .Empty {
		release_slot(task, u64(slot))
	}
	clear_handle(task, request_slot)
}
