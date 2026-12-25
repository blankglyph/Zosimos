package storage

import "os:abi"

// Volume i uses method BLOCK+i. The kernel limits each provider to its own
// method, so a driver serving several volumes always knows which one is asking.
BLOCK :: 0x424c4b
VOLUMES :: 3
// Init writes the volume's index and the provider's zero-based attempt before
// the volume ID in the unused tail of the private startup packet.
PROVIDER_ATTEMPTS :: 4
PROVIDER_INDEX :: 502
PROVIDER_ATTEMPT :: 503
VOLUME_OFFSET :: 504
Block_Request :: struct { op, index, id: u64 }
Block_Info :: struct { rights, transport, last: u64 }
#assert(size_of(Block_Info) == size_of(Block_Request))

// Private trusted boot records. All range quantities are in 4 KiB
// blocks. No request from a provider carries or changes a range.
MOUNTS_VERSION :: 3
BLOCK_GRANT_VERSION :: 2
BLOCK_READ :: 1
BLOCK_WRITE :: 2
Block_Range :: struct {
	medium_blocks, first, blocks, rights: u64,
}

// A physical drive's own report, read over its own protocol. It recognizes
// the medium recorded for this installation and never authenticates one.
// Assigned marks a serial that a VM launcher gave to one host file it had
// already recognized. The virtual controller and model may then change.
Drive_Kind :: enum u32 { None, ATA, NVMe, Virtio, Assigned }
Drive_Identity :: struct {
	kind: Drive_Kind,
	child: u32, // NVMe namespace, otherwise zero. A SATA port is only a location.
	serial: [20]u8, // printable text, padded with spaces
	model: [40]u8,
	_: u32,
	unique: [16]u8, // the namespace's own identifier, zero if it has none
}
#assert(size_of(Drive_Identity) == 88)

@(private)
drive_text :: proc "contextless" (text: []u8) -> (present: bool) {
	ended := false
	for &c in text {
		if c == 0 { ended = true; c = 32; continue }
		if ended || c < 32 || c > 126 { return false }
		if c != 32 { present = true }
	}
	return present
}

// A blank or unprintable serial identifies nothing and yields no identity.
drive_identity :: proc "contextless" (kind: Drive_Kind, child: u32, serial: [20]u8, model: [40]u8 = {}, unique: [16]u8 = {}) -> Drive_Identity {
	id := Drive_Identity{kind=kind, child=child, serial=serial, model=model, unique=unique}
	if !drive_text(id.serial[:]) { return {} }
	if !drive_text(id.model[:]) { id.model = {} }
	return id
}

// Without a recorded identity nothing matches, including another blank one.
same_drive :: proc "contextless" (expected, observed: Drive_Identity) -> bool {
	if expected.kind == .None || observed.kind == .None { return false }
	if expected.kind == .Assigned { return observed.child <= 1 && expected.serial == observed.serial }
	return expected == observed
}
// What a driver found once every drive behind its controller has answered, one
// bit per volume. It is the first reply while any drive is there, otherwise
// the exit code. An ordinary exit code means that a drive did not answer.
DRIVES_ANSWERED :: 0x44
Drive_Report :: struct {
	held: u8,
	refused: u8, // the recorded drive, with contents or a layout that do not match
	shared: u8, // two drives report the recorded identity
	answered: u8,
}
#assert(size_of(Drive_Report) == size_of(u32))

// A person may use a drive this installation did not recognize, for one boot.
// Survey only reads. It takes a drive number and a volume number. Check and
// Admit take the seal of the survey the person saw, for exactly one drive and
// volume. Check comes before anything is asked to make the drive writable. Its
// result is a readiness that also names the place where the driver saw it.
BLOCK_SURVEY :: 0x534712
BLOCK_ADMIT :: 0x534720 // one method per drive and volume
BLOCK_CHECK :: 0x534740 // the same
OFFERS :: 8 // the most drives one controller can offer
#assert(OFFERS*VOLUMES <= BLOCK_CHECK-BLOCK_ADMIT)
block_checked :: proc "contextless" (k: u64, place: u32) -> u64 { return u64(place)<<32 | BLOCK_CHECK+k }
Survey_State :: enum u32 { None, Ready, Busy, Unreadable, Size, Layout, Foreign, Older, Later }
Drive_Survey :: struct {
	state: Survey_State,
	transport, per_block: u32,
	documents, apps: u32,
	counted: b32, // both counts are exact
	sectors: u64,
	volume, generation, contents: u64, // contents is the digest of its table
	drive: Drive_Identity,
	// Where the drive sits behind its controller: NVMe namespace, SATA port plus one, or
	// zero for a controller that is the drive. It tells a VM launcher which one is
	// meant and never whether it is the right one.
	place, _: u32,
	seal: u64, // covers every field above
}
#assert(size_of(Drive_Survey) <= size_of(abi.Payload))

// What must surround the range on its medium. Raw is an image that owns the
// whole medium. Absent evidence never means raw.
Layout_Kind :: enum u64 { None, Raw, GPT }
Block_Layout :: struct {
	kind: Layout_Kind,
	disk, partition: [16]u8, // GPT identifiers in their on-disk byte order
}

// Every volume that could be behind the controller. Unused entries are zero.
Block_Volume :: struct {
	region: Block_Range,
	drive: Drive_Identity,
	layout: Block_Layout,
}
Block_Grant :: struct {
	version: u64,
	lifetime: abi.PCI_Lifetime,
	volumes: [VOLUMES]Block_Volume,
}

valid_region :: proc "contextless" (r: Block_Range) -> bool {
	return (r.rights == BLOCK_READ || r.rights == BLOCK_READ|BLOCK_WRITE) &&
	       r.blocks > 0 && r.first < r.medium_blocks && r.blocks <= r.medium_blocks-r.first
}

Mounts :: struct {
	version: u64,
	// Index corresponds to a provisioned PCI slot (5, 6, 7).
	volumes: [VOLUMES]u64,
	collections: [5]u64,
	regions: [VOLUMES]Block_Range,
	drives: [VOLUMES]Drive_Identity,
	layouts: [VOLUMES]Block_Layout,
}
#assert(size_of(Mounts) == 69*8 && size_of(Block_Grant) <= size_of(abi.Payload))
#assert(offset_of(abi.Startup, data)%align_of(Block_Grant) == 0)
