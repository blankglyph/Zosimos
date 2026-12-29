package init

import "os:abi"
import "os:catalog"
import "os:image"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// Only a private loader receives a mapping route. One preparation owns
// it until cancellation or start. No storage call originates in init.
Construction :: struct {
	slot, child: int,
	selector: [255]u8,
	length: u8,
	layout: abi.Image,
	offset: [len(abi.Image{}.segments)]u64,
	page: [abi.PAGE]u8,
	partial: int, // segment + 1, or zero between pages
	ready: bool,
}
constructions: [protocol.GRID_WINDOWS]Construction

configure_loader :: proc "contextless" (start: ^abi.Startup, child, slot: int) -> int {
	provider := root_provider(0)
	if provider <= 0 { return fs.OFFLINE }
	builds := protocol.add_grant(start, "builds")
	mapping := protocol.add_grant(start, "mapping")
	if builds < 0 || mapping < 0 { return abi.INVALID }
	if rc := rt.grant_endpoint(child, builds, provider, fs.LOAD_ROOT, true); rc != 0 { return rc }
	return rt.grant_endpoint(child, mapping, abi.SELF, protocol.LOAD_FIRST+u64(slot))
}

discard_load :: proc "contextless" (record: ^Command_Record) {
	c := record.loading
	if c == nil { return }
	// Also withdraw the guard on an outstanding package read. A new
	// worker for this slot cannot inherit any old mapping authority.
	if rt.revoke(protocol.LOAD_FIRST+u64(c.slot)) != 0 { rt.exit(1) }
	if c.child > 0 && rt.invoke(abi.SYS_ABORT, c.child) != 0 { rt.exit(1) }
	abort_build(&builds_in_use,record.row.id)
	record.loading = nil
}

prepare_installed :: proc "contextless" (index: catalog.Index, m: ^abi.Message, count: int) -> int {
	if !persistent || count != 1 || m.length < 2 || m.length > 256 || m.bytes[0] != protocol.LOAD_VERSION {
		return abi.INVALID
	}
	key := string(m.bytes[1:m.length])
	if !protocol.valid_selector(key) || catalog.protected(key) { return abi.NOT_FOUND }
	if _, found := catalog.lookup(index, key); found { return abi.DENIED }
	method, rc := rt.accept_local(abi.REPLY_HANDLE)
	if rc != 0 || !protocol.is_execution(method) { return abi.DENIED }
	slot := int(method-protocol.EXECUTE_FIRST)
	record := &commands[slot]
	if record.root <= 0 || record.loading != nil { return abi.DENIED }
	c := &constructions[slot]
	c^ = {slot=slot}
	c.length = u8(copy(c.selector[:], transmute([]u8)key))
	launch: abi.Payload
	n, ok := protocol.encode_launch(launch[:], key, nil)
	if !ok { return abi.INVALID }
	collect_builds()
	if status := reserve_build(&builds_in_use, record.row.id, mounts.collections[0]); status != 0 { return status }
	record.loading = c
	worker := spawn({key="appload", label="appload"}, launch[:n], .Loader, slot)
	if worker < 0 { discard_load(record); return worker }
	wait := rt.invoke(abi.SYS_MAKE_WAIT, worker)
	if wait < 0 { discard_load(record); rt.close(worker) }
	return wait
}

// Verify the bounded recipe independently before using a reservation.
// Never treat a source field as an address in the factory.
valid_plan :: proc "contextless" (p: ^protocol.Load_Plan, volume: u64) -> bool {
	if p.version != protocol.LOAD_VERSION || p.action != protocol.LOAD_PLAN || p.reserved != {} ||
	   volume == 0 || p.volume != volume || p.seal <= 5 || p.layout.count > len(p.layout.segments) { return false }
	out := abi.Image{entry=p.layout.entry}
	for seg in p.layout.segments[:p.layout.count] {
		if seg.source != 0 || seg.flags > 7 || seg.memory_size == 0 { return false }
		part := image.Program{kind=1, address=seg.address, filesz=seg.file_size, memsz=seg.memory_size, flags=u32(seg.flags)}
		if !image.add_program(&out, part, 0, abi.IMAGE_LIMIT-abi.USER_BASE, abi.USER_BASE, abi.IMAGE_LIMIT) { return false }
	}
	return out == p.layout && image.valid_entry(&out)
}

// Accept at most one page per service turn. Fragment boundaries follow
// storage packets only in the worker. Every unused page tail is zero.
append_packet :: proc "contextless" (c: ^Construction, m: ^abi.Message) -> (u64, u64, int) {
	h: protocol.Load_Header
	if m.length < size_of(h) || m.length > len(m.bytes) { return 0, 0, abi.INVALID }
	copy((cast(^[size_of(h)]u8)&h)[:], m.bytes[:size_of(h)])
	i := int(h.segment)
	if h.version != protocol.LOAD_VERSION || h.action != protocol.LOAD_DATA || h.reserved != 0 ||
	   u64(i) >= c.layout.count || c.partial != 0 && c.partial != i+1 { return 0, 0, abi.INVALID }
	seg, at := c.layout.segments[i], c.offset[i]
	if u64(h.offset) != at || at >= seg.memory_size { return 0, 0, abi.INVALID }
	pos, size := at%abi.PAGE, m.length-size_of(h)
	n := u64(0)
	if at < seg.file_size { n = min(u64(protocol.LOAD_BYTES), abi.PAGE-pos, seg.file_size-at) }
	if size != n { return 0, 0, abi.INVALID }
	if pos == 0 { c.page = {} }
	copy(c.page[pos:], m.bytes[size_of(h):m.length])
	if pos+n < abi.PAGE && at+n < seg.file_size {
		c.partial, c.offset[i] = i+1, at+n
		return 0, 0, 0
	}
	c.partial, c.offset[i] = 0, at-pos+abi.PAGE
	return seg.address+at-pos, seg.flags, 0
}

complete_image :: proc "contextless" (c: ^Construction) -> bool {
	if c.partial != 0 || c.layout.count == 0 { return false }
	for seg, i in c.layout.segments[:c.layout.count] {
		if c.offset[i] < seg.memory_size { return false }
	}
	return true
}

map_installed :: proc "contextless" (m: ^abi.Message, count: int) -> int {
	slot := m.op-protocol.LOAD_FIRST
	record := &commands[slot]
	c := record.loading
	if count != 0 || c == nil || c.ready || m.length < 2 || m.bytes[0] != protocol.LOAD_VERSION { return abi.DENIED }
	if c.child == 0 {
		p: protocol.Load_Plan
		if m.length != size_of(p) { return abi.INVALID }
		copy((cast(^[size_of(p)]u8)&p)[:], m.bytes[:size_of(p)])
		if !valid_plan(&p, mounts.collections[0]) { return abi.BAD_IMAGE }
		b := build_for(&builds_in_use,record.row.id)
		if b == nil || b.volume != p.volume || b.access != 0 || b.seal != 0 { return abi.DENIED }
		child := create(&p.layout, .App, 0, 0, protocol.EXECUTE_FIRST+slot)
		if child < 0 { return child }
		// Publish the transient reference before the worker makes its
		// last check on the exact storage grant.
		c.child, c.layout = child, p.layout
		b.seal, b.digest = p.seal, p.digest
		return 0
	}
	if m.bytes[1] == protocol.LOAD_READY {
		if m.length != 2 || !complete_image(c) { return abi.INVALID }
		c.ready = true
		return 0
	}
	address, flags, rc := append_packet(c, m)
	if rc != 0 || address == 0 { return rc }
	(cast(^[abi.PAGE]u8)uintptr(abi.BUFFER))^ = c.page
	return rt.invoke(abi.SYS_MAP, c.child, int(address), int(flags))
}

live_builds :: proc "contextless" (m: ^abi.Message, count: int) {
	if count != 0 || m.length != 1 || m.bytes[0] != fs.VERSION { rt.reply(abi.INVALID); return }
	collect_builds()
	live, ok := build_snapshot(&builds_in_use,mounts.collections[0])
	if !ok { rt.reply(fs.OFFLINE); return }
	m^ = {length=size_of(live)}
	copy(m.bytes[:], (cast(^[size_of(live)]u8)&live)[:])
	rt.reply(0)
}
