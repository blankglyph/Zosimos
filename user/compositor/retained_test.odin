#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"
import "os:render"

@(test)
retained_output_tracks_moved_occluded_and_removed_crops :: proc(t: ^testing.T) {
	// Compare the complete image against a per-pixel walk, including
	// the task bar, arbitrary overlaps, reordered layers and odd pitches.
	w,h :: 79,53
	bg := protocol.RGB{41,72,103}
	data: [16][51*26+2]protocol.RGB
	for &src,i in data {
		for &p,j in src { p = {u8(3+i),u8(1+j),u8(81*i+7*j)} }
	}
	old: Previous_Image
	output: [w*h]protocol.RGB
	for turn in 1..=126 {
		id := protocol.Frame_Id{1+u64(turn/64),2,u64(turn)}
		extent := protocol.Extent{w,h}
		if turn == 51 { extent = {w-2,h-1} }
		stack: [16]render.Bound_Layer
		count := (turn*7)%17
		for &s,i in stack[:count] {
			width, height := 1+(i+turn*11)%48,1+(5*i+turn)%26
			x,y := (17*i+turn*3)%(w-1-width),(13*i+turn*7)%(h-height)
			s = {{{u32(x),u32(y),u32(width),u32(height)},
			      data[(i+turn)%16][1:][:51*(height-1)+width],true},51}
		}
		prior := output
		request := compose_image(&old,id,extent,stack[:count],output[:],bg)
		r := request.damage
		testing.expect(t,request.id == id && r.width > 0 && r.height > 0 &&
		                 r.x+r.width <= extent[0] && r.y+r.height <= extent[1])
		if turn == 1 || turn == 51 || turn == 52 || turn == 64 {
			testing.expect(t,request.base == {} && r == {0,0,extent[0],extent[1]})
		}
		for y in 0..<extent[1] {
			for x in 0..<extent[0] {
				color := bg
				if y >= extent[1]-TASK_BAR_HEIGHT { color = taskbar_row(int(y+TASK_BAR_HEIGHT-extent[1])) }
				for layer in stack[:count] {
					a := layer.area
					if x >= a.x && x < a.x+a.width && y >= a.y && y < a.y+a.height {
						color = layer.pixels[(y-a.y)*51+x-a.x]
					}
				}
				n := y*extent[0]+x
				if output[n] != color || prior[n] != color &&
				   (x < r.x || x >= r.x+r.width || y < r.y || y >= r.y+r.height) {
					testing.expect(t,false)
					return
				}
			}
		}
	}
}

@(test)
a_single_edit_in_place_only_dirties_its_span :: proc(t: ^testing.T) {
	src: [3*35]protocol.RGB
	output: [53*9]protocol.RGB
	frame: Previous_Image
	stack := [1]render.Bound_Layer{{{{3,4,33,3},src[1:],true},35}}
	for i in 0..<33 {
		src[36+i][i%3] += 1
		p := compose_image(&frame,{7,2,u64(i+1)},{53,9},stack[:],output[:],{})
		if i > 0 { testing.expect(t,p.base.sequence == u64(i) && p.damage == {3+u32(i),5,1,1}) }
		testing.expect(t,output[5*53+3+i] == src[36+i])
	}
	same := compose_image(&frame,{7,2,34},{53,9},stack[:],output[:],{})
	testing.expect(t,same.damage == {0,0,1,1} && same.base == {7,2,33})
}

@(test)
exclusive_clear_covers_page_slack_but_never_the_peers :: proc(t: ^testing.T) {
	size :: protocol.CLIENT_SCENE_PAGES*abi.PAGE
	data := make([]u8,size+18)
	defer delete(data)
	for offset in 0..=1 {
		for &b in data { b = 0xd4 }
		clear_client_tail(cast(^[size]u8)&data[offset])
		for b,i in data {
			want := u8(0) if i >= protocol.CLIENT_SLOT*3+offset && i < offset+size else u8(0xd4)
			if b != want { testing.expect(t,false); return }
		}
	}
}

@(test)
retained_edits_stop_at_the_first_and_last_changed_pixel :: proc(t: ^testing.T) {
	// An odd stride and crop misalign successive rows. Use pairs that
	// straddle the 16-pixel comparisons and the right edge of the image.
	w,h :: 91,7
	bg := protocol.RGB{13,18,30}
	src: [h*(w+5)+1]protocol.RGB
	for &p,i in src { p = {u8(i),11,23} }
	pixels := src[1:]
	stack := [1]render.Bound_Layer{{{{0,0,w,h},pixels,true},w+5}}
	prior: Previous_Image
	out: [w*h]protocol.RGB
	n := u64(1)
	compose_image(&prior,{1,2,n},{w,h},stack[:],out[:],bg)
	lefts := []int{0,1,15,16,17,31,32,48,63,64,w-2,w-1}
	for left in lefts {
		for right in left..<w {
			a, b := 2*(w+5)+left, 4*(w+5)+right
			pixels[a][1] ~= 1
			pixels[b][2] ~= 2
			n += 1
			job := compose_image(&prior,{1,2,n},{w,h},stack[:],out[:],bg)
			if !testing.expect(t,job.damage == protocol.Rect{u32(left),2,u32(right-left+1),3}) { return }
			for p,i in out {
				if p != pixels[(i/w)*(w+5)+i%w] { testing.expect(t,false); return }
			}
		}
	}
}

@(test)
span_comparison_covers_each_channel_and_stops_before_the_next_pixel :: proc(t: ^testing.T) {
	a,b: [69]protocol.RGB
	testing.expect(t,!same_pixels(a[:3],b[:2]))
	for n in 0..=65 {
		x,y := a[1:][:n],b[2:][:n]
		b[2+n] = {1,2,3}
		if !testing.expect(t,same_pixels(x,y)) { return }
		for &px in y {
			for &channel in px {
				channel = 128
				if !testing.expect(t,!same_pixels(x,y)) { return }
				channel = 0
			}
		}
		b[2+n] = {}
	}
}
