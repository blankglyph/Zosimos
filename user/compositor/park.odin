package compositor

import "os:protocol"

// Only the two fixed terminal painters use this representation. A parked
// window remains available even if its painter is stalled when selected.
// Intern complete colours. Never quantize or accept an ambiguous index.
Parked_Front :: struct {
	colours: [4096]u32,
	indices: [protocol.GRID_CAPACITY*3/2]u8,
}
#assert(size_of(Parked_Front) == protocol.PARK_BYTES)

store_front :: proc "contextless" (p: ^Parked_Front, pixels: []protocol.RGB) -> bool {
	if len(pixels) > protocol.GRID_CAPACITY { return false }
	p.colours = {}
	last, slot := u32(0),u32(0)
	for rgb,i in pixels {
		v := u32(rgb[0]) | u32(rgb[1])<<8 | u32(rgb[2])<<16 | 1<<24
		if v != last {
			slot = (v*0x9e3779b9)>>20
			for n := 0; p.colours[slot] != 0 && p.colours[slot] != v; n += 1 {
				if n == 64 { return false }
				slot = (slot+1)&4095
			}
			p.colours[slot] = v
			last = v
		}
		at := i/2*3
		if i%2 == 0 {
			p.indices[at],p.indices[at+1] = u8(slot),u8(slot>>8)
		} else {
			p.indices[at+1] |= u8(slot<<4)
			p.indices[at+2] = u8(slot>>4)
		}
	}
	return true
}

read_front :: proc "contextless" (p: ^Parked_Front, pixels: []protocol.RGB) {
	for &rgb,i in pixels {
		at := i*3/2
		word := u16(p.indices[at]) | u16(p.indices[at+1])<<8
		v := p.colours[word>>4 if i%2 == 1 else word&4095]
		rgb = {u8(v),u8(v>>8),u8(v>>16)}
	}
}
