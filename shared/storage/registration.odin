package storage

import "os:protocol"

// Canonical little-endian v1 record. The installer supplies only Candidate.
// The volume assigns identities, location, policy and rollback together.
Candidate :: struct {
	app_id: [16]u8,
	digest: [32]u8,
	native_abi, requested: u32,
	length: u8,
	command: [255]u8,
}
REG_MAGIC :: "NREG\x01\x00\x00\x00"
PERSONAL :: 1
MANUAL :: 1
LOCAL_OWNER :: 1
Registration :: struct {
	magic: [8]u8,
	volume, id, revision, token, active, rollback, owner: u64,
	installation: [16]u8,
	previous: [32]u8,
	scope, policy, pinned: u8,
	reserved: [5]u8,
	build: Candidate,
}
#assert(size_of(Candidate) == 312 && size_of(Registration) == 432 && size_of(Registration) <= CHUNK)

candidate_bytes :: proc "contextless" (c: ^Candidate) -> string {
	return string((cast(^[size_of(Candidate)]u8)c)[:])
}
registration_bytes :: proc "contextless" (r: ^Registration) -> string {
	return string((cast(^[size_of(Registration)]u8)r)[:])
}
valid_candidate :: proc "contextless" (c: ^Candidate) -> bool {
	return stored_candidate(c) && protocol.executable_request(c.requested)
}

// Recovery can preserve a registration that this build cannot execute.
stored_candidate :: proc "contextless" (c: ^Candidate) -> bool {
	if c.app_id == {} || c.native_abi == 0 || !protocol.preservable_request(c.requested) ||
	   !protocol.valid_selector(string(c.command[:c.length])) { return false }
	for b in c.command[c.length:] { if b != 0 { return false } }
	return true
}
decode_registration :: proc "contextless" (data: string, r: ^Registration) -> bool {
	if len(data) != size_of(Registration) { return false }
	copy((cast(^[size_of(Registration)]u8)r)[:], transmute([]u8)data)
	return string(r.magic[:]) == REG_MAGIC && r.reserved == {} &&
	       r.volume != 0 && r.id > 5 && r.revision != 0 && r.token != 0 && r.installation != {} &&
	       r.active > 5 && r.rollback != r.active && (r.rollback == 0) == (r.revision == 1) &&
	       (r.rollback != 0 || r.previous == {}) && r.owner == LOCAL_OWNER &&
	       r.scope == PERSONAL && r.policy == MANUAL && r.pinned == 0 && stored_candidate(&r.build)
}

// The storage provider asks the factory at reclamation time.
// This survives a provider restart without persisting transient leases.
BUILD_LIMIT :: 4
Live_Builds :: struct {
	version, volume: u64,
	seals: [BUILD_LIMIT]u64,
	digests: [BUILD_LIMIT][32]u8,
}

valid_plan :: proc "contextless" (h: Header) -> bool {
	return h == (Header{version=VERSION, action=.Plan, volume=h.volume, id=h.id,
	                    revision=h.revision, offset=h.offset, token=h.token}) &&
	       h.volume != 0 && h.token != 0 && h.offset != 0 && (h.id == 0) == (h.revision == 0) &&
	       (h.offset == h.revision || h.offset == h.revision+1)
}
