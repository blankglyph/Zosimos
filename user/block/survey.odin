package block

import rt "os:native"
import fs "os:storage"
import "os:store"

// Every drive that answered at startup. A person may choose one of them for a
// volume whose own drive was not recognized. Nothing here writes to a drive.
Offer :: struct {
	unit: Unit,
	drive: fs.Drive_Identity,
}
offers: [fs.OFFERS]Offer
offered: int

offer_drive :: proc "contextless" (drive: fs.Drive_Identity, unit: Unit) {
	if offered < len(offers) { offers[offered] = {unit, drive}; offered += 1 }
}

// Ask the drive again. Another one could have taken its place since startup.
same_offer :: proc "contextless" (o: Offer, lane: int) -> bool {
	switch o.unit.transport {
	case 1:
		reported = {}
		virtio_identity()
	case 5:
		if !nvme_controller() { return false }
		unit, answered := nvme_namespace(o.unit.child)
		if !answered || unit != o.unit { return false }
	case:
		if start_port(o.unit.child, lane) != o.unit.sectors || sector_count != o.unit.per_block { return false }
	}
	return reported == o.drive
}

survey_first: u64
survey_block :: proc "contextless" (block: u64) -> ^store.Page { return read_block(survey_first+block) }

// Everything a person needs to decide, and everything that must still hold
// when they answer. The recorded size and layout apply to a chosen drive too.
survey_drive :: proc "contextless" (n, i: int, expected: []fs.Block_Volume, s: ^fs.Drive_Survey) {
	s^ = {}
	if n >= offered || i >= len(expected) || expected[i] == {} { return }
	examine(offers[n], i, expected, s)
	seal_survey(s)
}

// A deferred statement would run too late for a returned value. Seal in place.
seal_survey :: proc "contextless" (s: ^fs.Drive_Survey) {
	s.seal = store.hash((cast(^[offset_of(fs.Drive_Survey, seal)]u8)s)[:])
}

examine :: proc "contextless" (o: Offer, i: int, expected: []fs.Block_Volume, s: ^fs.Drive_Survey) {
	is_sata := o.unit.transport != 1 && o.unit.transport != 5
	s.drive, s.sectors, s.per_block, s.transport = o.drive, o.unit.sectors, o.unit.per_block, u32(o.unit.transport)
	s.place = o.unit.child+1 if is_sata else o.unit.child
	// Never touch a drive that is in use. For SATA even looking would stop its port.
	for v, j in volumes {
		if (j != i || v.serving) && v.state == .Held && v.unit.child == o.unit.child { s.state = .Busy; return }
	}
	current = o.unit
	current.lane = fs.VOLUMES
	s.state = survey_contents(o, expected[i], is_sata, s)
	// Nothing may still be using the shared pages when the next request arrives.
	if unsettled || o.unit.transport == 5 && !settled || is_sata && !stop_port() { rt.exit(2) }
}

survey_contents :: proc "contextless" (o: Offer, expected: fs.Block_Volume, is_sata: bool, s: ^fs.Drive_Survey) -> fs.Survey_State {
	if !same_offer(o, fs.VOLUMES) { return .Unreadable }
	if _, fits := bind_window(expected.region, o.unit.sectors, o.unit.per_block, is_sata); !fits { return .Size }
	if !check_layout(expected.layout, expected.region, o.unit.per_block, read_block) { return .Layout }
	survey_first = expected.region.first
	found, contents := store.summarize(survey_block, expected.region.blocks)
	switch contents {
	case .Ready:
	case .Unreadable: return .Unreadable
	case .Foreign: return .Foreign
	case .Older: return .Older
	case .Later: return .Later
	}
	s.volume, s.generation, s.contents = found.volume, found.generation, found.digest
	s.documents, s.apps, s.counted = found.documents, found.apps, b32(found.counted)
	return .Ready
}

// Serve the drive only if it is still exactly what the person was shown.
check_drive :: proc "contextless" (n, i: int, expected: []fs.Block_Volume, shown: u64) -> (place: u32, rc: int) {
	// No answer may move a volume to another drive while someone uses it.
	if i >= len(volumes) || volumes[i].serving { return 0, fs.EXISTS }
	s: fs.Drive_Survey
	survey_drive(n, i, expected, &s)
	return s.place, 0 if s.state == .Ready && s.seal == shown else fs.CONFLICT
}

// The launcher may have made the drive writable since the check, so compare again.
admit_drive :: proc "contextless" (n, i: int, expected: []fs.Block_Volume, shown: u64) -> int {
	if _, rc := check_drive(n, i, expected, shown); rc != 0 { return rc }
	unit := offers[n].unit
	is_sata := unit.transport != 1 && unit.transport != 5
	if is_sata {
		unit.lane = i
		if start_port(unit.child, i) != unit.sectors || reported != offers[n].drive {
			if !stop_port() { rt.exit(2) }
			return fs.CONFLICT
		}
	}
	window, bound := bind_window(expected[i].region, unit.sectors, unit.per_block, is_sata)
	if !bound { return fs.CONFLICT }
	volumes[i] = {state=.Held, unit=unit, window=window}
	return 0
}
