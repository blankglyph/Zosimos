package abi

// Optional private memory extension v1. No existing call or structure changes.
// The first bytes of the fixed message page carry the request and response.
PRIVATE_REGION :: 0x4d5201
REGION_RESERVE :: 1
REGION_COMMIT :: 2
REGION_DECOMMIT :: 3
REGION_RELEASE :: 4
REGION_QUERY :: 5

REGION_STALE :: -101
REGION_LIMIT :: -102
REGION_RECORDS :: -103
REGION_GAP :: -104
REGION_BACKING :: -105
REGION_UNSUPPORTED :: -106
REGION_OVERLAP :: -107

Region_Request :: struct {
	op, id, revision: u64,
	offset, bytes, alignment: u64, // Byte offsets relative to the reservation.
}

Region_Result :: struct {
	id, revision, base, bytes: u64,
	changed: u64, // Data pages. Never a promise about physical refunds.
	account, records, directories, leaves, data: u64, // Owner's charged frames by type.
	committed, readable, writable: u64, // Pages in the queried interval.
}

#assert(max(size_of(Region_Request),size_of(Region_Result)) <= size_of(Message))
