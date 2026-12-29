#+build !freestanding
package init

import "core:testing"
import "os:abi"
import "os:protocol"

recipe :: proc() -> protocol.Load_Plan {
	p := protocol.Load_Plan{version=protocol.LOAD_VERSION, action=protocol.LOAD_PLAN, volume=37, seal=6,
	                       requested=protocol.OUTPUT_REQUEST}
	p.layout.entry = abi.USER_BASE+3
	p.layout.count = 2
	p.layout.segments[0] = {abi.USER_BASE, 0, 512, 512, abi.R|abi.X}
	p.layout.segments[1] = {abi.USER_BASE+4096, 0, 0, 4100, abi.R|abi.W}
	return p
}

@(test)
only_bounded_recipes_enter_construction :: proc(t: ^testing.T) {
	p := recipe()
	testing.expect(t, valid_plan(&p, 37) && !valid_plan(&p, 38))
	testing.expect(t, !valid_plan(&p,37,true))
	for request in ([]u32{0, 3, 0x10003, 0x1000a, 0x20002, 0x10002, 0x10006, 0x1000e}) {
		p.requested = request
		testing.expect(t, !valid_plan(&p,37))
		testing.expect_value(t, valid_plan(&p,37,true), protocol.executable_request(request))
	}
	for i in 0..<12 {
		p = recipe()
		s := &p.layout.segments[0]
		switch i {
		case 0: p.layout.entry = s.address+s.file_size
		case 1: s.flags |= abi.W
		case 2: s.address += 1
		case 3: s.source = abi.BUNDLE
		case 4: s.memory_size = max(u64)
		case 5: s.file_size += 1
		case 6: p.layout.segments[1].address = s.address
		case 7: p.layout.segments[1].address = abi.IMAGE_LIMIT
		case 8: p.layout.count = 9
		case 9: p.version += 1
		case 10: p.reserved[1] = 1
		case 11: p.seal = 1
		}
		testing.expect(t, !valid_plan(&p, 37))
	}
}

packet :: proc(segment: u8, offset: u32, n: int) -> abi.Message {
	h := protocol.Load_Header{version=protocol.LOAD_VERSION, action=protocol.LOAD_DATA, segment=segment, offset=offset}
	m := abi.Message{length=size_of(h)+u64(n)}
	copy(m.bytes[:], (cast(^[size_of(h)]u8)&h)[:])
	for &b in m.bytes[size_of(h):m.length] { b = 123 }
	return m
}

@(test)
page_fragments_require_exact_offsets_and_a_complete_image :: proc(t: ^testing.T) {
	c := Construction{layout=recipe().layout}
	for bad in ([]abi.Message{packet(0, 0, 0), packet(0, 1, 504), packet(0, 0, 503), packet(2, 0, 0), packet(1, 0, 1)}) {
		m := bad
		_, _, rc := append_packet(&c, &m)
		testing.expect_value(t, rc, abi.INVALID)
	}
	m := packet(0, 0, 504)
	a, flags, rc := append_packet(&c, &m)
	testing.expect(t, rc == 0 && a == 0 && !complete_image(&c))
	_, _, rc = append_packet(&c, &m)
	testing.expect_value(t, rc, abi.INVALID)
	m = packet(1, 0, 0)
	_, _, rc = append_packet(&c, &m)
	testing.expect_value(t, rc, abi.INVALID)
	m = packet(0, 504, 8)
	a, flags, rc = append_packet(&c, &m)
	testing.expect(t, rc == 0 && a == abi.USER_BASE && flags == abi.R|abi.X)
	testing.expect(t, c.page[0] == 123 && c.page[511] == 123 && c.page[512] == 0)
	for offset: u32 = 0; offset < 4100; offset += 4096 {
		testing.expect(t, !complete_image(&c))
		m = packet(1, offset, 0)
		a, flags, rc = append_packet(&c, &m)
		testing.expect(t, rc == 0 && a == abi.USER_BASE+4096+u64(offset) && flags == abi.R|abi.W && c.page == {})
	}
	testing.expect(t, complete_image(&c))
	_, _, rc = append_packet(&c, &m)
	testing.expect_value(t, rc, abi.INVALID)
}
