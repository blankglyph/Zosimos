package protocol

// Private CPU handoff. The owner derives these identities from its grants,
// never from a caller's choice of address or window. Sequence is local to
// one allocation and survives a change of producer.
Frame_Id :: struct {
	generation, allocation, sequence: u64,
}

// One record per allocation. A copied output has its own record. Neither
// presentation nor the lifetime of another allocation changes this one.
Frame_Lease :: struct {
	id: Frame_Id,
	phase: enum { Free, Writing, Submitted, Reading, Released },
	readers: [2]int, // Exact read grants in the CPU implementation.
}

begin_frame_write :: proc "contextless" (lease: ^Frame_Lease, generation, allocation: u64) -> (Frame_Id, bool) {
	if lease.phase != .Free || generation == 0 || allocation == 0 ||
	   generation < lease.id.generation || lease.id.sequence == max(u64) ||
	   (lease.id.allocation != 0 && lease.id.allocation != allocation) { return {}, false }
	lease.id = {generation, allocation, lease.id.sequence+1}
	lease.phase = .Writing
	return lease.id, true
}

// Call after validating a complete image and withdrawing the writer.
submit_frame :: proc "contextless" (lease: ^Frame_Lease, id: Frame_Id) -> bool {
	if lease.phase != .Writing || lease.id != id { return false }
	lease.phase = .Submitted
	return true
}

// Register the entire set before any reader can run. A failed handoff
// must withdraw any provisional grants before rejecting the submission.
accept_frame :: proc "contextless" (lease: ^Frame_Lease, id: Frame_Id, readers: []int) -> bool {
	if lease.phase != .Submitted || lease.id != id || len(readers) == 0 ||
	   len(readers) > len(lease.readers) { return false }
	for reader, i in readers {
		if reader <= 0 { return false }
		for previous in readers[:i] { if previous == reader { return false } }
	}
	copy(lease.readers[:], readers)
	lease.phase = .Reading
	return true
}

// A controller retaining a read grant may lend the same immutable image
// to a replacement worker. Register its fresh mapping before it runs.
// Neither a completion nor a failed registration releases the retained read.
lend_frame :: proc "contextless" (lease: ^Frame_Lease, id: Frame_Id, retained, fresh: int) -> bool {
	if lease.phase != .Reading || lease.id != id || retained <= 0 || fresh <= 0 || fresh == retained {
		return false
	}
	held := false
	free := -1
	for reader, i in lease.readers {
		if reader == fresh { return false }
		if reader == retained { held = true }
		if reader == 0 { free = i }
	}
	if !held || free < 0 { return false }
	lease.readers[free] = fresh
	return true
}

// Cancel an unpublished write or a definitively rejected submission
// after access has been withdrawn. Uncertain acceptance must stay held.
discard_frame :: proc "contextless" (lease: ^Frame_Lease, id: Frame_Id) -> bool {
	if lease.id != id || (lease.phase != .Writing && lease.phase != .Submitted) { return false }
	lease.phase = .Released
	return true
}

// Completion requires proof of withdrawal or confirmed CPU task teardown.
// A timeout, cancellation or presentation event alone gives no such proof.
finish_frame_read :: proc "contextless" (lease: ^Frame_Lease, id: Frame_Id, grant: int) -> bool {
	if lease.phase != .Reading || lease.id != id || grant <= 0 { return false }
	for &reader in lease.readers {
		if reader != grant { continue }
		reader = 0
		if lease.readers == {} { lease.phase = .Released }
		return true
	}
	return false
}

// Retain readiness until the exact release is collected, even if the
// producer has not yet reached its wait.
collect_frame_release :: proc "contextless" (lease: ^Frame_Lease, id: Frame_Id) -> bool {
	if lease.phase != .Released || lease.id != id { return false }
	lease.phase = .Free
	return true
}
