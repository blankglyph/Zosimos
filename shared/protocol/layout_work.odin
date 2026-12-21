package protocol

// Private pull method for the bundled layout exercise.
LAYOUT_PULL :: 0x4c59_0001

// One UI owner, one document. These names match work, never grant access.
// Only the owner can mint a request. Keep its counter across worker restarts.
Layout_Job :: struct {
	window, revision, request, columns: u64,
}

Layout_Work :: struct {
	last: u64,
	active, wanted: Layout_Job,
}

// Replace pending work without copying document bytes. The owner snapshots
// the latest text and geometry only when the worker pulls the next job.
request_layout :: proc "contextless" (work: ^Layout_Work, window, revision, columns: u64) -> bool {
	if window == 0 || revision == 0 || columns == 0 || work.last == max(u64) { return false }
	work.last += 1
	work.wanted = {window, revision, work.last, columns}
	return true
}

take_layout :: proc "contextless" (work: ^Layout_Work) -> (Layout_Job, bool) {
	if work.active != {} || work.wanted == {} { return {}, false }
	work.active = work.wanted
	return work.active, true
}

// Invalidate presentation immediately. Keep the worker occupied until its
// exact result arrives or the owner has observed its exit.
cancel_layout :: proc "contextless" (work: ^Layout_Work) {
	work.wanted = {}
}

Layout_Disposition :: enum { Invalid, Discard, Apply }

finish_layout :: proc "contextless" (work: ^Layout_Work, id: Layout_Job) -> Layout_Disposition {
	if id == {} || id != work.active { return .Invalid }
	work.active = {}
	if id != work.wanted { return .Discard }
	work.wanted = {}
	return .Apply
}

// Call only after collecting the worker's exit. Preserve a newer request
// and let the owner decide whether to retry a failed current calculation.
layout_worker_exited :: proc "contextless" (work: ^Layout_Work) {
	if work.active == work.wanted { work.wanted = {} }
	work.active = {}
}
