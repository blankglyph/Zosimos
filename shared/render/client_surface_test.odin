#+build !freestanding
package render

import "core:testing"
import "os:protocol"

@(test)
bounded_client_rows_and_private_rollback :: proc(t: ^testing.T) {
	initial := protocol.CLIENT_INITIAL
	img := Client_Image{initial,64,2432,1245216,1,1,0,.RGB24_sRGB}
	end,ok := visible_end(img,initial,img.limit)
	testing.expect(t,ok && end == img.limit)
	for i in 0..<16 {
		bad := img
		n := end
		switch i {
		case 0: n -= 1
		case 1: bad.limit -= 1
		case 2: bad.stride = 800
		case 3: bad.offset = max(u64)
		case 4: bad.limit = max(u64)
		case 5: bad.stride = max(u64)
		case 6: bad.size[0] = max(u32)
		case 7: bad.size[1] = max(u32)
		case 8: bad.size = {}
		case 9: bad.flags = 1
		case 10: bad.format = .Unknown
		case 11: bad.version += 1
		case 12: bad.scale += 1
		case 13: bad.stride = 0
		case 14: bad.size = {799,512}
		case 15: bad.offset = end-1
		}
		_,accepted := visible_end(bad,initial,n)
		testing.expect(t,!accepted)
	}
	full := Client_Image{protocol.CLIENT_MAX,0,2880,protocol.CLIENT_BYTES,1,1,0,.RGB24_sRGB}
	last,exact := visible_end(full,full.size,full.limit)
	testing.expect(t,exact && last == protocol.CLIENT_BYTES)
	for size in ([]protocol.Extent{{961,576},{960,577},{0,384},{640,0},{639,384},{640,383},{max(u32),max(u32)}}) {
		bad := full
		bad.size = size
		_,valid := visible_end(bad,size,bad.limit)
		testing.expect(t,!valid)
	}
	bytes := make([]u8,protocol.CLIENT_BYTES)
	defer delete(bytes)
	for &b in bytes { b = 0xfe }
	slot := make([]protocol.RGB,968*620)
	defer delete(slot)
	keep := make([]protocol.RGB,960*576)
	defer delete(keep)
	frame := slot[:808*556]
	for y in 0..<512 {
		for x in 0..<800 {
			pixel := protocol.RGB{17,83,211}
			if x == 799 { pixel = {211,83,17} }
			if y == 511 { pixel[1] = 7 }
			at := 64+y*2432+x*3
			copy(bytes[at:][:3],pixel[:])
		}
	}
	trusted := protocol.RGB{4,5,6}
	for &p in frame { p = trusted }
	testing.expect(t,!copy_client(frame,initial,img,bytes[:end-1]) && body_row(frame,initial,0)[0] == trusted)
	testing.expect(t,copy_client(frame,initial,img,bytes[:end]))
	for p,i in frame {
		x,y := i%808-4,i/808-40
		expected := trusted
		if x >= 0 && x < 800 && y >= 0 && y < 512 {
			expected = {17,83,211}
			if x == 799 { expected = {211,83,17} }
			if y == 511 { expected[1] = 7 }
		}
		if p != expected { testing.expect(t,false); return }
	}
	for y := 0; y < 512; y += 16 { testing.expect(t,mirror_rows(frame,keep,initial,y,y+16,false)) }
	for &b in bytes { b = 3 }
	testing.expect(t,copy_client(slot,full.size,full,bytes))
	testing.expect(t,body_row(slot,full.size,575)[959] == {3,3,3})
	for &p in slot { p = {} } // withdrawn scene slot
	testing.expect(t,mirror_rows(frame,keep,initial,0,512,true))
	testing.expect(t,body_row(frame,initial,511)[799] == {211,7,17} && frame[0] == {} && slot[len(slot)-1] == {})
}

@(test)
trusted_viewport_and_minimum_controls :: proc(t: ^testing.T) {
	size := protocol.CLIENT_MIN
	screen := protocol.Extent{1920,1024}
	r,ok := place_client(size,screen,-176,985)
	testing.expect(t,ok && r == {0,596,648,428})
	// Centred 552 x 208 confirmation between a 56 px header and a
	// 76 px footer. Three complete 160 x 52 actions including Save.
	for i in 0..<3 {
		x := r.x+4+(size[0]-552)/2+22+u32(i)*174
		y := r.y+40+56+(size[1]-56-76-208)/2+100
		testing.expect(t,x >= r.x+4 && x+160 <= r.x+r.width-4 && y+52 <= r.y+r.height-4)
	}
	_,small := place_client(size,{647,427},0,0)
	testing.expect(t,!small)
	v := protocol.Rect{4,40,640,384}
	crop,valid := client_crop(size,-10,-20,v,screen)
	testing.expect(t,valid && crop.area == {4,40,626,324} && crop.offset == 100*648+18)
	right,shown := client_crop(size,600,400,v,screen)
	testing.expect(t,shown && right.area == {600,400,44,24})
	for pos in ([]i32{min(i32),-800,1920,max(i32)}) {
		_,hit := client_crop(size,pos,pos,v,screen)
		testing.expect(t,!hit)
	}
}
