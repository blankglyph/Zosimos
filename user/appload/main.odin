package appload

import "os:abi"
import app "os:application"
import "os:image"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

gate, document: int
method: u64
// ELF file ranges may overlap or appear in any order. One partial page
// per segment suffices even if the file is much larger than the image.
pages: [len(abi.Image{}.segments)][abi.PAGE]u8

read :: proc "contextless" (doc: int, request: fs.Header) -> (fs.Header, string, int) {
	return fs.rpc(doc, request, guard=gate)
}

selected :: proc "contextless" (r: ^fs.Registration) -> (fs.Header, int) {
	h, raw, rc := read(document, {action=.Selected})
	if rc != 0 { return {}, rc }
	if !fs.decode_registration(raw, r) || h.id != r.active || h.volume != r.volume ||
	   h.writable != 0 || h.durable != 1 || h.revision != 1 || h.length > 64<<20 ||
	   h.directory != 0 || h.length == 0 { return {}, fs.CORRUPT }
	if !protocol.executable_request(r.build.requested) { return {}, fs.NEWER_APP }
	return h, 0
}

submit :: proc "contextless" (data: string) -> int {
	m := rt.message()
	m^ = {op=method, length=u64(len(data))}
	copy(m.bytes[:], transmute([]u8)data)
	return rt.invoke(abi.SYS_CALL, gate, 0, abi.REPLY_VALUE)
}

// Read just enough to size construction. The complete pass below must
// independently yield the same layout and the registered digest.
preflight :: proc "contextless" (info: fs.Header) -> (abi.Image, int) {
	s := app.begin(info.length)
	for s.hash.bytes < info.length {
		data, issue := app.document_chunk(document, read, info, s.hash.bytes)
		if issue != "" { return {}, fs.IO }
		if app.feed(&s, transmute([]u8)data) != "" { return {}, abi.BAD_IMAGE }
		if s.elf.phnum > 0 && s.index == u64(s.elf.phnum) { break }
	}
	if !image.valid_entry(&s.layout) { return {}, abi.BAD_IMAGE }
	return s.layout, 0
}

send_page :: proc "contextless" (idx: int, offset, n: u64) -> int {
	// No file bytes on a BSS page. One empty packet maps a zero page.
	pos := u64(0)
	for {
		end := min(n, pos+protocol.LOAD_BYTES)
		h := protocol.Load_Header{version=protocol.LOAD_VERSION, action=protocol.LOAD_DATA,
		                          segment=u8(idx), offset=u32(offset+pos)}
		m := rt.message()
		m^ = {op=method, length=size_of(h)+end-pos}
		copy(m.bytes[:], (cast(^[size_of(h)]u8)&h)[:])
		copy(m.bytes[size_of(h):], pages[idx][pos:end])
		if rc := rt.invoke(abi.SYS_CALL, gate, 0, abi.REPLY_VALUE); rc != 0 { return rc }
		if end == n { break }
		pos = end
	}
	return 0
}

map_chunk :: proc "contextless" (layout: ^abi.Image, at: u64, data: []u8) -> int {
	for seg, i in layout.segments[:layout.count] {
		first := size_of(app.Header)+seg.source
		end := min(first+seg.file_size, at+u64(len(data)))
		for pos := max(at, first); pos < end; {
			offset := pos-first
			start := offset%abi.PAGE
			n := min(abi.PAGE-start, end-pos)
			copy(pages[i][start:start+n], data[pos-at:pos-at+n])
			pos += n
			if start+n == abi.PAGE || pos == first+seg.file_size {
				if rc := send_page(i, offset-start, start+n); rc != 0 { return rc }
			}
		}
	}
	return 0
}

load :: proc "contextless" (selector: string) -> int {
	r: fs.Registration
	info, status := selected(&r)
	if status != 0 { return status }
	if string(r.build.command[:r.build.length]) != selector { return fs.CORRUPT }
	window := protocol.window_request(r.build.requested)
	route := window == (method == protocol.LOAD_WINDOW)
	compatible := r.build.native_abi == abi.VERSION && route
	s := app.begin(info.length)
	layout: abi.Image
	rc: int
	if compatible {
		layout, rc = preflight(info)
		if rc != 0 { return rc }
		plan := protocol.Load_Plan{version=protocol.LOAD_VERSION, action=protocol.LOAD_PLAN,
		                           requested=r.build.requested, volume=r.volume, seal=r.active,
		                           digest=r.build.digest, layout=layout}
		for &seg in plan.layout.segments { seg.source = 0 }
		if rc = submit(string((cast(^[size_of(plan)]u8)&plan)[:])); rc != 0 { return rc }
	} else {
		// Inspect the leased bytes against the recorded requirement.
		// No construction, pages or ready message on this branch.
		s.expected = r.build.native_abi
	}
	for s.hash.bytes < info.length {
		at := s.hash.bytes
		chunk, issue := app.document_chunk(document, read, info, at)
		if issue != "" { return fs.IO }
		// Mapping calls reuse the IPC page. Hash and map the same copy.
		packet: [fs.CHUNK]u8
		n := copy(packet[:], transmute([]u8)chunk)
		if app.feed(&s, packet[:n]) != "" { return abi.BAD_IMAGE }
		if compatible {
			if rc = map_chunk(&layout, at, packet[:n]); rc != 0 { return rc }
		}
	}
	h, digest, issue := app.finish(&s)
	if issue != "" || compatible && s.layout != layout || digest != r.build.digest || h.app_id != r.build.app_id ||
	   h.native_abi != r.build.native_abi || h.requested != r.build.requested ||
	   h.command != r.build.command || h.length != r.build.length { return fs.CORRUPT }
	for seg, i in layout.segments[:layout.count] {
		for offset := (seg.file_size+abi.PAGE-1)/abi.PAGE*abi.PAGE; offset < seg.memory_size; offset += abi.PAGE {
			if rc = send_page(i, offset, 0); rc != 0 { return rc }
		}
	}
	// For a compatible build the factory now pins it. Confirm the lease
	// still names the current selection before relinquishing it.
	last: fs.Registration
	final, check := selected(&last)
	if check != 0 { return check }
	if final != info || last != r { return fs.CONFLICT }
	if h.native_abi != abi.VERSION { return protocol.abi_status(h.native_abi) }
	if !route { return protocol.LOAD_DESKTOP if window else protocol.LOAD_COMMAND }
	ready := [2]u8{protocol.LOAD_VERSION, protocol.LOAD_READY}
	return submit(string(ready[:]))
}

@(export)
user_main :: proc "c" () -> ! {
	gate = rt.handle("mapping")
	root := rt.handle("builds")
	if gate <= 0 || root <= 0 || rt.invoke(abi.SYS_ENDPOINT_INFO, gate) != abi.REPLY_VALUE { rt.exit(abi.DENIED) }
	method = rt.message().op
	selector := rt.program()
	document = fs.open(root, .Select_Command, selector, guard=gate)
	rt.close(root)
	if document <= 0 { rt.exit(document) }
	rt.exit(load(selector))
}
