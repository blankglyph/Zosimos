#+build !freestanding
package store_v2

import "core:testing"

// The fixtures use literal disk bytes, independent of the encoder and its offsets.
@(test)
file_fixture :: proc(t: ^testing.T) {
	h := Header{
		id = 0x0807060504030201, parent = 9, revision = 0x100, size = 4097,
		checksum = 0x1234, token = 0x11223344, mtime_valid = true, mtime_ns = -2,
	}
	runs := []Extent{{0, 0x0102030405, 1}, {1, 45, 1}}
	prefix := [?]u8{
		1,2,3,4,5,6,7,8, 9,0,0,0,0,0,0,0,
		0,1,0,0,0,0,0,0, 1,16,0,0,0,0,0,0,
		0x34,0x12,0,0,0,0,0,0, 0x44,0x33,0x22,0x11,0,0,0,0,
		1,1,1,0,48,0,0,0, 254,255,255,255,255,255,255,255,
		0,0,0,0,0,0,0,0, 5,4,3,2,1,0,0,0, 1,0,0,0,0,0,0,0,
		1,0,0,0,0,0,0,0, 45,0,0,0,0,0,0,0, 1,0,0,0,0,0,0,0,
	}
	want: Record
	copy(want[:], prefix[:])
	got, status := encode_file(h, runs, timestamps = true)
	testing.expect(t, status == .Ok && got == want)
	obj, rc := decode(want[:], timestamps = true)
	testing.expect(t, rc == .Ok && obj.kind == .File && obj.header == h)
	testing.expect(t, obj.extent_count == 2 && obj.extents[0] == runs[0] && obj.extents[1] == runs[1])
}

@(test)
directory_fixture :: proc(t: ^testing.T) {
	h := Header{id = 9, parent = 1, revision = 2, size = 2}
	entries := []Entry{{10, "ab"}, {0x0807060504030201, "é"}}
	prefix := [?]u8{
		9,0,0,0,0,0,0,0, 1,0,0,0,0,0,0,0,
		2,0,0,0,0,0,0,0, 2,0,0,0,0,0,0,0,
		0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,
		2,3,0,0,22,0,0,0, 0,0,0,0,0,0,0,0,
		10,0,0,0,0,0,0,0, 2,'a','b',
		1,2,3,4,5,6,7,8, 2,0xc3,0xa9,
	}
	want: Record
	copy(want[:], prefix[:])
	got, status := encode_directory(h, entries)
	testing.expect(t, status == .Ok && got == want)
	// Offset the record as well as the second entry.
	buf: [193]u8
	copy(buf[1:], want[:])
	obj, rc := decode(buf[1:])
	testing.expect(t, rc == .Ok && obj.kind == .Directory && obj.header == h)
	testing.expect(t, obj.entries[0] == entries[0] && obj.entries[1] == entries[1])
}

@(test)
timestamps :: proc(t: ^testing.T) {
	h := Header{id = 2, revision = 1}
	raw, status := encode_file(h, nil)
	testing.expect(t, status == .Ok && raw[50] == 0 && raw[52] == 0)
	obj, rc := decode(raw[:], timestamps = true)
	testing.expect(t, rc == .Ok && !obj.header.mtime_valid && obj.extent_count == 0)
	h.mtime_valid = true
	_, status = encode_file(h, nil)
	testing.expect(t, status == .Invalid)
	for ns in ([]i64{0, -1, min(i64), max(i64)}) {
		h.mtime_ns = ns
		raw, status = encode_file(h, nil, timestamps = true)
		testing.expect(t, status == .Ok && raw[50] == 1)
		obj, rc = decode(raw[:], timestamps = true)
		testing.expect(t, rc == .Ok && obj.header == h)
		_, rc = decode(raw[:])
		testing.expect(t, rc == .Invalid)
	}
	h.mtime_valid = false
	_, status = encode_file(h, nil, timestamps = true)
	testing.expect(t, status == .Invalid)
	raw[50] = 0
	_, rc = decode(raw[:], timestamps = true)
	testing.expect(t, rc == .Invalid)
}

@(test)
header_validation :: proc(t: ^testing.T) {
	h := Header{id = 2, parent = 1, revision = 1}
	raw, status := encode_directory(h, nil)
	testing.expect(t, status == .Ok)
	obj, rc := decode(raw[:])
	testing.expect(t, rc == .Ok && obj.header == h && obj.kind == .Directory)
	buf: [193]u8
	copy(buf[:], raw[:])
	for n in 0..=len(buf) {
		if n == 192 { continue }
		_, rc = decode(buf[:n])
		testing.expect(t, rc == .Invalid)
	}
	for bad in ([][2]u8{
		{0,0}, {8,2}, {16,0}, {24,1}, {31,255}, {48,0}, {48,1}, {48,255},
		{49,0}, {49,1}, {49,2}, {49,5}, {49,255}, {50,2}, {51,1},
		{52,129}, {55,255}, {56,1}, {64,1}, {191,1},
	}) {
		r := raw
		r[bad[0]] = bad[1]
		_, rc = decode(r[:])
		testing.expectf(t, rc == .Invalid, "byte %d = %d", bad[0], bad[1])
	}
	for pair in ([][2]u8{{1,2}, {1,5}, {2,4}}) {
		raw[48], raw[49] = pair[0], pair[1]
		_, rc = decode(raw[:])
		testing.expect(t, rc == .Unsupported)
	}
	_, rc = encode_file({id = 0, revision = 1}, nil)
	testing.expect(t, rc == .Invalid)
	_, rc = encode_directory({id = 1, revision = 0}, nil)
	testing.expect(t, rc == .Invalid)
}

@(test)
merge_before_promotion :: proc(t: ^testing.T) {
	h := Header{id = 2, revision = 1, size = 6 * BLOCK_BYTES}
	runs := []Extent{{0,90,1}, {1,80,1}, {2,70,1}, {3,60,1}, {4,50,1}, {5,51,1}}
	raw, status := encode_file(h, runs)
	testing.expect(t, status == .Ok && raw[52] == 120)
	obj, rc := decode(raw[:])
	testing.expect(t, rc == .Ok && obj.extent_count == 5 && obj.extents[4] == Extent{4,50,2})
	for b in raw[184:] { testing.expect(t, b == 0) }
	runs[5].physical = 52
	raw, status = encode_file(h, runs)
	testing.expect(t, status == .Needs_Tree && raw == Record{})
	for &e, i in runs { e.physical = 100 + u64(i) }
	raw, status = encode_file(h, runs)
	testing.expect(t, status == .Ok && raw[52] == 24)
	obj, rc = decode(raw[:])
	testing.expect(t, rc == .Ok && obj.extent_count == 1 && obj.extents[0] == Extent{0,100,6})
}

@(test)
extent_arithmetic :: proc(t: ^testing.T) {
	h := Header{id = 2, revision = 1, size = max(u64)}
	raw, status := encode_file(h, []Extent{{0,64,1<<52}})
	testing.expect(t, status == .Ok)
	obj, rc := decode(raw[:])
	testing.expect(t, rc == .Ok && obj.header.size == max(u64) && obj.extents[0].count == 1<<52)
	h.size = BLOCK_BYTES + 1
	raw, status = encode_file(h, []Extent{{0,98,2}}, volume_blocks = 100)
	testing.expect(t, status == .Ok)
	_, rc = decode(raw[:], volume_blocks = 99)
	testing.expect(t, rc == .Invalid)
	for bad in ([]Extent{{0,98,0}, {0,98,1}, {1,98,2}, {0,99,2}, {0,100,2}, {0,4,max(u64)}}) {
		_, rc = encode_file(h, []Extent{bad}, volume_blocks = 100)
		testing.expect(t, rc == .Invalid)
	}
	_, rc = encode_file(h, []Extent{{0,max(u64)-1,2}})
	testing.expect(t, rc == .Invalid)
	for i in 72..<80 { raw[i] = 255 }
	_, rc = decode(raw[:])
	testing.expect(t, rc == .Invalid)
}

@(test)
malformed_extents :: proc(t: ^testing.T) {
	h := Header{id = 2, revision = 1, size = 3 * BLOCK_BYTES}
	raw, status := encode_file(h, []Extent{{0,10,2}, {2,5,1}})
	testing.expect(t, status == .Ok)
	for bad in ([][2]u8{
		{52,49}, {64,1}, {80,0}, {80,1}, {88,1}, {88,3}, // lengths, gap and overlap
		{96,10}, {96,11}, {96,12}, // physical overlap or unmerged neighbor
		{104,2}, {111,255}, {112,1},
	}) {
		r := raw
		r[bad[0]] = bad[1]
		_, rc := decode(r[:])
		testing.expectf(t, rc == .Invalid, "byte %d = %d", bad[0], bad[1])
	}
	_, rc := encode_file(h, []Extent{{0,10,1}, {1,30,1}, {2,10,1}})
	testing.expect(t, rc == .Invalid)
}

@(test)
directory_capacity :: proc(t: ^testing.T) {
	h := Header{id = 2, revision = 1, size = 1}
	name: [256]u8
	for &b in name { b = 'x' }
	for n in 0..=256 {
		entry := Entry{3, string(name[:n])}
		raw, status := encode_directory(h, []Entry{entry})
		if n == 0 || n == 256 {
			testing.expect(t, status == .Invalid)
		} else if n > 119 {
			testing.expect(t, status == .Needs_Tree && raw == Record{})
		} else {
			testing.expect(t, status == .Ok && int(raw[52]) == 9+n)
			obj, rc := decode(raw[:])
			testing.expect(t, rc == .Ok && obj.entries[0] == entry)
		}
	}
	entries: [13]Entry
	for &b, i in name[:13] {
		b = 'a' + u8(i)
		entries[i] = {u64(10+i), string(name[i:i+1])}
	}
	h.size = 12
	r, rc := encode_directory(h, entries[:12])
	testing.expect(t, rc == .Ok && r[52] == 120)
	_, rc = decode(r[:])
	testing.expect(t, rc == .Ok)
	h.size = 13
	_, rc = encode_directory(h, entries[:])
	testing.expect(t, rc == .Needs_Tree)
}

@(test)
malformed_directories :: proc(t: ^testing.T) {
	h := Header{id = 2, revision = 1, size = 2}
	raw, status := encode_directory(h, []Entry{{3,"a"}, {4,"b"}})
	testing.expect(t, status == .Ok)
	for bad in ([][2]u8{
		{24,1}, {24,3}, {52,21}, {64,0}, {72,0}, {72,255}, {73,'/'}, {73,'.'},
		{74,0}, {82,2}, {83,0}, {83,0xc0}, {83,'a'}, {83,'A'},
	}) {
		r := raw
		r[bad[0]] = bad[1]
		_, rc := decode(r[:])
		testing.expectf(t, rc == .Invalid, "byte %d = %d", bad[0], bad[1])
	}
	for name in ([]string{"", ".", "..", "a", "A", "b/c", "b\x00", "\xed\xa0\x80"}) {
		_, rc := encode_directory(h, []Entry{{3,"a"}, {4,name}})
		testing.expect(t, rc == .Invalid)
	}
	_, rc := encode_directory(h, []Entry{{3,"a"}})
	testing.expect(t, rc == .Invalid)
}

@(test)
canonical_round_trips :: proc(t: ^testing.T) {
	file, file_status := encode_file({id = 7, revision = 5, size = 5000}, []Extent{{0,64,2}})
	dir, dir_status := encode_directory({id = 8, revision = 4, size = 3}, []Entry{{1,"A"}, {2,"a"}, {3,"abc"}})
	testing.expect(t, file_status == .Ok && dir_status == .Ok)
	// A single bit change may still represent a different valid object.
	// Every accepted representation must reproduce the exact source bytes.
	for seed in ([]Record{file, dir}) {
		for bit in 0..<8*len(Record) {
			r := seed
			r[bit/8] ~= 1 << uint(bit%8)
			obj, status := decode(r[:], timestamps = true)
			if status != .Ok { continue }
			again: Record
			switch obj.kind {
			case .File:
				again, status = encode_file(obj.header, obj.extents[:obj.extent_count], timestamps = true)
			case .Directory:
				again, status = encode_directory(obj.header, obj.entries[:int(obj.header.size)], timestamps = true)
			}
			testing.expectf(t, status == .Ok && r == again, "bit %d", bit)
		}
	}
}
