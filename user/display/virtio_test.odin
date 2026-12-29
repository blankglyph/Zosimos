#+build !freestanding
package display

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
two_window_batch_validates_every_region_before_staging :: proc(t: ^testing.T) {
	w, h :: protocol.WINDOW_WIDTH, protocol.WINDOW_HEIGHT
	d := abi.Display_Layout{2*w,h,2*w+1,abi.BGRX}
	batch := protocol.Output_Batch{version=protocol.OUTPUT_VERSION}
	bodies: [protocol.GRID_WINDOWS]protocol.Bulk_Output
	testing.expect(t, !decode_batch(&batch, d, &bodies))
	for &win, i in batch.windows {
		win.area = {u32(i)*w,0,w,h}
		win.count, win.body[0] = 1, {0,48,2,1}
	}
	left, right := &batch.windows[0], &batch.windows[1]
	left.header, right.caret = 1, {1,48,1,1}
	for bad in ([4]protocol.Rect{{w-1,0,w,h},{max(u32),0,w,h},{w,0,w,h+1},{w,1,w,h}}) {
		right.area = bad
		testing.expect(t, !decode_batch(&batch, d, &bodies))
	}
	right.area = {w,0,w,h}
	right.count = len(right.body)+1
	testing.expect(t, !decode_batch(&batch, d, &bodies))
	right.count, right.body[0][1] = 1, 47
	testing.expect(t, !decode_batch(&batch, d, &bodies))
	right.body[0][1], right.caret.width = 48, max(u32)
	testing.expect(t, !decode_batch(&batch, d, &bodies))
	right.caret.width = 1
	testing.expect(t, decode_batch(&batch, d, &bodies))

	src := new([protocol.GRID_WINDOWS][protocol.WINDOW_PIXELS]protocol.RGB)
	defer free(src)
	src[0][0], src[1][0] = {1,2,3}, {4,5,6}
	src[0][48*w], src[1][48*w] = {7,8,9}, {10,11,12}
	pixels := make([]u32, d.height*d.stride)
	defer delete(pixels)
	screen := Scanout{d,pixels}
	pair := Scanout_Pair{repair={0,48,1,1}, hidden=1}
	testing.expect(t, stage_batch(&pair, &screen, &batch, &bodies, src))
	y := 48*d.stride
	testing.expect(t, pixels[0] == 0x010203 && pixels[w] == 0)
	testing.expect(t, pixels[y] == 0x070809 && pixels[y+w] == 0x0a0b0c)
	testing.expect(t, pixels[y+w+1] == pixel(d.format, {91,228,197}) && pixels[y+2*w] == 0)
	testing.expect(t, pair.hidden == 1 && pair.changed == {0,0,w+2,49})
}

@(test)
bulk_body_cannot_overwrite_trusted_header :: proc(t: ^testing.T) {
	w, h :: protocol.WINDOW_WIDTH, protocol.WINDOW_HEIGHT
	p := protocol.Bulk_Output{version=protocol.BULK_VERSION, area={1,1,w,h}}
	p.damage.count = 1
	d := abi.Display_Layout{w+1,h+1,w+2,abi.BGRX}
	p.damage.rects[0] = {0,47,1,2}
	testing.expect(t, !valid_output(&p, d))
	p.damage.rects[0] = {w-1,h-1,1,1}
	p.slot = protocol.GRID_WINDOWS
	testing.expect(t, !valid_output(&p, d))
	p.slot, p.area.x = 1, max(u32)
	testing.expect(t, !valid_output(&p, d))
	p.area.x = 1
	testing.expect(t, valid_output(&p, d))
	pixels := make([]u32, d.stride*d.height)
	defer delete(pixels)
	src := make([]protocol.RGB, w*h)
	defer delete(src)
	src[len(src)-1] = {1,2,3}
	// Completely overwritten stale pixels require no read of the old backing.
	pair := Scanout_Pair{repair={w,h,1,1}}
	screen := Scanout{d,pixels}
	testing.expect(t, stage_output(&pair, &screen, &p, src))
	testing.expect(t, pixels[len(pixels)-2] == 0x010203 && pixels[len(pixels)-1] == 0)
	testing.expect(t, pair.changed == {w,h,1,1})
}

@(test)
backing_splits_runs_at_image_boundary :: proc(t: ^testing.T) {
	p :: abi.PAGE
	n :: abi.GPU_IMAGE_BYTES
	ranges := [3]abi.GPU_Range{{p,n-p,0}, {2*n,2*p,0}, {4*n,n-p,0}}
	dst: [3]abi.GPU_Range
	testing.expect(t, backing(ranges[:], dst[:], 1, 2) == 2)
	testing.expect(t, dst[0] == ranges[0] && dst[1] == {2*n,p,0})
	testing.expect(t, backing(ranges[:], dst[:], 2, 2) == 2)
	testing.expect(t, dst[0] == {2*n+p,p,0} && dst[1] == ranges[2])
	testing.expect(t, backing(ranges[:], dst[:1], 2, 2) == 0)
	testing.expect(t, backing(ranges[:2], dst[:], 1, 2) == 0)
	testing.expect(t, backing(ranges[:], dst[:], 3, 2) == 0)
	for bad in ([]abi.GPU_Range{{p,0,0},{1,n-p,0},{p,n,0},{p,n-p,1},{abi.dma_limit(0x10501af4),n-p,0},{0,n-p,0},{1<<32,n-p,0},{p,max(u32),0}}) {
		ranges[0] = bad
		testing.expect(t, backing(ranges[:], dst[:], 1, 2) == 0)
	}
}

@(test)
alternating_damage_repairs_only_the_previous_change :: proc(t: ^testing.T) {
	a, b: [8]u32
	s := Scanout{{3,2,4,abi.BGRX},a[:]}
	pair := Scanout_Pair{front=b[:], hidden=1}
	fill :: proc(s: ^Scanout, pair: ^Scanout_Pair, r: protocol.Rect, value: u8) -> int {
		m: abi.Message
		if !protocol.encode_rect(&m, r, []protocol.RGB{{0,0,value}}) { return abi.INVALID }
		return present(s, &m, 0, pair)
	}
	full :: proc "contextless" (d: abi.Display_Layout, r: protocol.Rect, resource: u32) -> bool {
		return r == {0,0,d.width,d.height}
	}
	row :: proc "contextless" (d: abi.Display_Layout, r: protocol.Rect, resource: u32) -> bool {
		return resource == 1 && r == {1,1,2,1}
	}
	testing.expect(t, fill(&s, &pair, {1,1,1,1}, 1) == abi.INVALID)
	testing.expect(t, fill(&s, &pair, {0,0,3,2}, 1) == 0 && commit(&pair, &s, full))
	testing.expect(t, !commit(&pair, &s, full))
	testing.expect(t, fill(&s, &pair, {2,1,1,1}, 2) == 0 && commit(&pair, &s, full))
	testing.expect(t, fill(&s, &pair, {1,1,1,1}, 3) == 0)
	testing.expect(t, a == {1,1,1,0,1,3,2,0} && b == {1,1,1,0,1,1,2,0})
	testing.expect(t, !commit(&pair, &s, full) && pair.hidden == 1 && pair.front[5] == 1)
	testing.expect(t, commit(&pair, &s, row) && pair.hidden == 2 && pair.front[5] == 3)
	// A new scene replaces an abandoned tile, even when the old batch
	// had already repaired the hidden image.
	testing.expect(t, fill(&s, &pair, {0,0,1,1}, 4) == 0)
	testing.expect(t, fill(&s, &pair, {0,0,3,2}, 5) == 0 && commit(&pair, &s, full))
	testing.expect(t, b == {5,5,5,0,5,5,5,0})
}

@(test)
virtio_mode_must_fit_backing :: proc(t: ^testing.T) {
	m := Gpu_Mode{rect={0,0,1920,1080}, enabled=1}
	d, ok := gpu_mode(m, false)
	testing.expect(t, ok && d == {1920,1080,1920,abi.BGRX})
	m.enabled = 0
	_, ok = gpu_mode(m, false)
	testing.expect(t, !ok)
	m.enabled = 1
	for size in ([][2]u32{{2048,1025}, {640,0}, {639,480}, {3440,1440}, {max(u32),max(u32)}}) {
		m.rect.width, m.rect.height = size[0], size[1]
		_, ok = gpu_mode(m, false)
		testing.expect(t, !ok)
	}
}

@(test)
paired_resource_size_is_independent_of_window_preference :: proc(t: ^testing.T) {
	for size in ([][2]u32{{1920,1080}, {1920,1371}, {1280,720}, {3440,1440}}) {
		m := Gpu_Mode{rect={0,0,size[0],size[1]}, enabled=1}
		d, ok := gpu_mode(m, true)
		testing.expect(t, ok && d == {1920,1080,1920,abi.BGRX})
		testing.expect(t, valid_layout(d, abi.GPU_IMAGE_BYTES/4))
	}
	for m in ([]Gpu_Mode{{rect={0,0,1920,1080}}, {rect={0,0,0,1080}, enabled=1}}) {
		_, ok := gpu_mode(m, true)
		testing.expect(t, !ok)
	}
}

@(test)
only_matching_fenced_completions_release_commands :: proc(t: ^testing.T) {
	h := Gpu_Header{kind=OK, flags=FENCE, fence=41}
	testing.expect(t, valid_completion(h, FLUSH, 41, 24))
	testing.expect(t, !valid_completion(h, FLUSH, 40, 24))
	testing.expect(t, !valid_completion(h, FLUSH, 41, 23))
	testing.expect(t, !valid_completion(h, GPU_INFO, 41, 408))
	h.flags = 0
	testing.expect(t, !valid_completion(h, FLUSH, 41, 24))
	h.flags, h.kind = FENCE, OK_DISPLAY
	testing.expect(t, valid_completion(h, GPU_INFO, 41, 408))
	testing.expect(t, !valid_completion(h, GPU_INFO, 41, 409))
	h.kind = 0x1200
	testing.expect(t, !valid_completion(h, FLUSH, 41, 24))
}

@(test)
bound_virtio_pci_capabilities :: proc(t: ^testing.T) {
	device := abi.Device_Info{bar=4, bytes=0x4000}
	cfg := &device.config
	cfg[0], cfg[13] = 0x10501af4, 64
	// Common at offset 0, then notify at offset 0x3000 with multiplier 4.
	cfg[16], cfg[17], cfg[19] = 0x01105009, 4, 4096
	cfg[20], cfg[21], cfg[22], cfg[23], cfg[24] = 0x02140009, 4, 0x3000, 4096, 4
	r, ok := registers(&device)
	testing.expect(t, ok && r.notify-r.common == 0x3000 && r.multiplier == 4)
	for malformed in ([]u32{0x02144009, 0x02100009, 0x0214fd09, 0x01140009}) {
		cfg[20] = malformed
		_, ok = registers(&device)
		testing.expect(t, !ok)
	}
	cfg[20], cfg[22] = 0x02140009, 0x3004
	_, ok = registers(&device)
	testing.expect(t, !ok)
	cfg[22], cfg[17] = 0x3000, 1
	_, ok = registers(&device)
	testing.expect(t, !ok)
}

@(test)
repair_only_uncovered_stale_pixels :: proc(t: ^testing.T) {
	// Move the first write through all edges of an older damage region.
	// The replacement pixels must stay untouched until the actual write.
	back, front: [6*8]u32
	for &v, i in front { v = u32(i+1) }
	s := Scanout{{7,6,8,abi.BGRX},back[:]}
	old := protocol.Rect{1,1,5,4}
	for x: u32 = 0; x < 7; x += 1 {
		for y: u32 = 0; y < 6; y += 1 {
			for w: u32 = 1; w <= 7-x; w += 1 {
				for h: u32 = 1; h <= 6-y; h += 1 {
					back = {}
					r := protocol.Rect{x,y,w,h}
					pair := Scanout_Pair{front=front[:], repair=old}
					testing.expect(t, stage(&pair, &s, r) && pair.repair == old && pair.changed == r)
					for value, i in back {
						px, py := u32(i%8), u32(i/8)
						stale := px >= 1 && px < 6 && py >= 1 && py < 5
						covered := px >= x && px < x+w && py >= y && py < y+h
						want := front[i] if stale && !covered else u32(0)
						if value != want {
							testing.expect_value(t, value, want)
							return
						}
					}
				}
			}
		}
	}
}

@(test)
cursor_moves_over_a_repaint_then_hides_without_a_trail :: proc(t: ^testing.T) {
	a, b: [9*8]u32
	s := Scanout{{8,8,9,abi.BGRX},a[:]}
	pair := Scanout_Pair{front=b[:], hidden=1}
	accept :: proc "contextless" (d: abi.Display_Layout, r: protocol.Rect, resource: u32) -> bool {
		return r.x+r.width <= d.width && r.y+r.height <= d.height
	}
	bodies: [protocol.GRID_WINDOWS]protocol.Bulk_Output
	batch := protocol.Output_Batch{version=protocol.OUTPUT_VERSION}
	old := protocol.Output_Batch{version=4, cursor={protocol.CURSOR_ARROW,{1,1}}}
	testing.expect(t, !decode_batch(&old, s.layout, &bodies))
	for bad in ([]protocol.Cursor_Update{{8,{}}, {0,{1,2}}, {1,{0,1}}, {2,{8,2}}, {2,{7,8}},
	                                     {protocol.CURSOR_TEXT,{8,0}}, {protocol.CURSOR_NE_SW,{0,8}}}) {
		batch.cursor = bad
		testing.expect(t, !decode_batch(&batch, s.layout, &bodies))
	}
	testing.expect(t, stage(&pair,&s,{0,0,8,8}))
	for y in 0..<8 { for &p in s.pixels[y*9:][:8] { p = 17 } }
	testing.expect(t, commit(&pair,&s,accept))
	for move, i in ([]protocol.Cursor_Update{{2,{1,1}}, {}, {2,{7,7}}, {1,{}}}) {
		if i == 1 {
			testing.expect(t, stage(&pair,&s,{1,1,1,1}))
			s.pixels[10] = 29
		} else {
			batch.cursor = move
			testing.expect(t, decode_batch(&batch, s.layout, &bodies))
			testing.expect(t, stage_batch(&pair,&s,&batch,&bodies,nil))
		}
		overlay_cursor(&pair,&s)
		testing.expect(t, commit(&pair,&s,accept))
		if i < 2 { testing.expect(t, pair.front[10] == 0 && pair.front[29] == 0xffffff) }
		if i == 2 { testing.expect(t, pair.front[70] == 0 && pair.front[10] == 29) }
	}
	for px, i in pair.front {
		testing.expect_value(t, px, u32(0 if i%9 == 8 else 29 if i == 10 else 17))
	}
}
