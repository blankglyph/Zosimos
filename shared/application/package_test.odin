#+build !freestanding
package application

import "core:testing"
import "core:crypto/sha2"
import "os:abi"
import "os:image"
import "os:sha256"
import fs "os:storage"

reference_hash :: proc(data: []u8) -> (result: [32]u8) {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, result[:])
	return
}

@(test)
build_hash_includes_all_blocks_and_padding :: proc(t: ^testing.T) {
	bytes: [8193]u8
	for &b, i in bytes { b = u8(i%251) }
	for length in ([]int{0, 1, 55, 56, 63, 64, 65, 119, 120, 456, 4096, len(bytes)}) {
		want := reference_hash(bytes[:length])
		for step in ([]int{1, 7, 64, 456, 8193}) {
			ctx := sha256.start_hash()
			for i := 0; i < length; i += step {
				sha256.hash_bytes(&ctx, bytes[i:min(length,i+step)])
			}
			testing.expect(t, sha256.finish_hash(&ctx) == want)
		}
	}
}

// The program table starts eight bytes before a storage packet boundary.
Fixture :: struct {
	header: Header,
	elf: image.Header,
	gap: [88]u8,
	ph: [2]image.Program,
	payload: [4096]u8,
}

fixture :: proc(f: ^Fixture) -> []u8 {
	f.header = {native_abi=abi.VERSION, requested=OUTPUT, length=3, executable_size=size_of(Fixture)-size_of(Header)}
	f.header.app_id[0] = 1
	copy(f.header.magic[:], transmute([]u8)string(MAGIC))
	copy(f.header.command[:], transmute([]u8)string("abc"))
	f.elf = {kind=2, machine=62, version=1, entry=abi.USER_BASE, phoff=u64(offset_of(Fixture, ph))-size_of(Header),
	         ehsize=size_of(image.Header), phsize=size_of(image.Program), phnum=2}
	copy(f.elf.ident[:], transmute([]u8)string("\x7fELF\x02\x01\x01"))
	f.ph[0] = {kind=1, flags=abi.R|abi.X, address=abi.USER_BASE, filesz=8, memsz=4096}
	f.ph[1] = {kind=1, flags=abi.R, address=abi.USER_BASE+4096, offset=4096, filesz=8, memsz=4096}
	return (cast(^[size_of(Fixture)]u8)f)[:]
}

@(test)
streaming_handles_split_headers_and_entire_payload :: proc(t: ^testing.T) {
	f: Fixture
	raw := fixture(&f)
	want := reference_hash(raw)
	for step in ([]int{1, 7, 55, 64, 295, 296, 320, 360, 447, 448, 456, 504, 4096}) {
		s := begin(u64(len(raw)))
		for i := 0; i < len(raw); i += step {
			testing.expect_value(t, feed(&s, raw[i:min(len(raw),i+step)]), "")
		}
		h, digest, issue := finish(&s)
		testing.expect(t, issue == "" && h == f.header && digest == want)
	}
	s := begin(u64(len(raw)))
	feed(&s, raw[:len(raw)-1])
	_, _, issue := finish(&s)
	testing.expect(t, issue != "")
	raw[len(raw)-1] = 7
	feed(&s, raw[len(raw)-1:])
	_, changed, status := finish(&s)
	testing.expect(t, status == "" && changed != want && changed == reference_hash(raw))
}

@(test)
invalid_plans_never_return_a_partial_result :: proc(t: ^testing.T) {
	f: Fixture
	data := fixture(&f)
	for i in 0..<10 {
		fixture(&f)
		switch i {
		case 0: f.elf.phoff = max(u64)-7
		case 1: f.elf.phoff = 8
		case 2: f.ph[1].address = abi.USER_BASE
		case 3: f.ph[1].address = abi.IMAGE_LIMIT
		case 4: f.ph[0].flags |= abi.W
		case 5: f.elf.entry += 8
		case 6: f.ph[1].kind = 3
		case 7: f.ph[1].offset = max(u64)
		case 8: f.header.requested = 3
		case 9: f.ph[1].memsz = 0
		}
		s := begin(u64(len(data)))
		for j := 0; j < len(data); j += 25 {
			feed(&s, data[j:min(j+25,len(data))])
		}
		h, digest, issue := finish(&s)
		testing.expect(t, issue != "" && h == {} && digest == {})
	}
}

Fake :: struct {
	data: []u8,
	reads, stats: int,
	fault: enum { None, Writable, Missing_Volume, Oversized, Lost, Changed, Empty, Extra, Offset, Revision,
	              Replaced, Resized, Late, Offline, Volume_Changed, Denied },
}

query :: proc "contextless" (doc: int, h: fs.Header) -> (fs.Header, string, int) {
	f := cast(^Fake)uintptr(doc)
	if h.action == .Stat {
		f.stats += 1
		info := fs.Header{action=.Stat, id=6, revision=4, volume=8, length=u64(len(f.data))}
		if f.fault == .Writable { info.writable = 1 }
		if f.fault == .Missing_Volume { info.volume = 0 }
		if f.fault == .Oversized { info.length = max(u64) }
		if f.stats == 2 {
			#partial switch f.fault {
			case .Replaced: info.id += 1
			case .Volume_Changed: info.volume += 1
			case .Resized: info.length += 1
			case .Late: info.revision += 1
			case .Offline: return {}, "", fs.OFFLINE
			}
		}
		return info, "", 0
	}
	if h.action != .Read || h.revision != 4 { return {}, "", abi.INVALID }
	f.reads += 1
	at := int(h.offset)
	reply := h
	if f.reads == 2 {
		#partial switch f.fault {
		case .Lost: return {}, "", abi.CLOSED
		case .Denied: return {}, "", abi.DENIED
		case .Changed: return {}, "", fs.CONFLICT
		case .Empty: return h, "", 0
		case .Extra: return h, string(f.data[:fs.CHUNK+1]), 0
		case .Offset: reply.offset -= 1
		case .Revision: reply.revision += 1
		}
	}
	return reply, string(f.data[at:min(at+fs.CHUNK,len(f.data))]), 0
}

@(test)
document_requires_one_read_only_revision_through_final_stat :: proc(t: ^testing.T) {
	f: Fixture
	src := Fake{data=fixture(&f)}
	doc := int(uintptr(&src))
	h, hash, rc := check_document(doc, query)
	testing.expect(t, rc == "" && h == f.header && hash == reference_hash(src.data))
	testing.expect(t, src.stats == 2 && src.reads > 1)
	for fault in type_of(src.fault) {
		if fault == .None { continue }
		src = {data=src.data, fault=fault}
		_, result, error := check_document(doc, query)
		testing.expect(t, result == {} && error != "")
		if fault == .Writable || fault == .Missing_Volume || fault == .Oversized {
			testing.expect_value(t, src.reads, 0)
		}
	}
}
