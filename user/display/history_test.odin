#+build !freestanding
package display

import "core:slice"
import "core:testing"
import "os:abi"
import "os:protocol"
import "os:render"

@(test)
confirmed_base_survives_only_cursor_updates_and_matching_publication :: proc(t: ^testing.T) {
	W,H,P :: 57,29,59
	accept :: proc "contextless" (d: abi.Display_Layout,r: protocol.Rect,resource: u32) -> bool {
		return r.width > 0 && r.height > 0 && r.x+r.width <= d.width && r.y+r.height <= d.height
	}
	for format in ([]u32{abi.RGBX,abi.BGRX}) {
		a,b,want: [P*H]u32
		src: [W*H]protocol.RGB
		for &p,i in src { p = {74,u8(i),u8(i*3)} }
		for i in 0..<P*H {
			if i%P >= W { a[i],b[i],want[i] = 0xfee5,0xfee5,0xfee5 }
		}
		s := Scanout{{W,H,P,format},a[:]}
		pair := Scanout_Pair{front=b[:],hidden=1}
		state: Final_State
		for i in 1..=40 {
			id := protocol.Frame_Id{2,7,u64(i)}
			at := (i%H)*W+3
			for &p in src[at:][:i] { p = {u8(i),9,8} }
			for p,n in src { want[(n/W)*P+n%W] = pixel(format,p) }
			r := protocol.Rect{3,u32(i%H),u32(i),1}
			prev := state.shown
			testing.expect(t,arm_image(&state,id))
			testing.expect(t,fill_image(&state,id,&s,src[:],&pair,prev,r))
			testing.expect(t,slice.equal(s.pixels,want[:]) && pair.changed == {})
			testing.expect(t,!commit(&pair,&s,accept))
			testing.expect(t,switch_image(&state,&pair,&s,{.Switch,prev,{}}) == abi.DENIED)
			testing.expect(t,switch_image(&state,&pair,&s,{.Switch,id,{protocol.CURSOR_ARROW,{W,H}}}) == abi.INVALID)
			testing.expect(t,pair.changed == {} && state.shown == prev && state.filled)
			if i > 1 { testing.expect(t,state.damage == cover(r,pair.cursor.area)) }
			testing.expect(t,switch_image(&state,&pair,&s,{.Switch,id,{protocol.CURSOR_ARROW,{5,12}}}) == 0)
			overlay_cursor(&pair,&s)
			testing.expect(t,commit(&pair,&s,accept))
			state.shown = id
			testing.expect(t,stage_cursor(&pair,&s,{protocol.CURSOR_TEXT,{21,10}}))
			overlay_cursor(&pair,&s)
			testing.expect(t,commit(&pair,&s,accept))
		}
	}
}

@(test)
invalid_damage_is_atomic_and_unknown_or_abandoned_bases_force_full_fill :: proc(t: ^testing.T) {
	a,b: [78]u32
	src: [78]protocol.RGB
	for &p in src { p = {7,8,9} }
	s := Scanout{{26,3,26,abi.BGRX},a[:]}
	pair := Scanout_Pair{front=b[:],hidden=1,repair={3,2,1,1}}
	base := protocol.Frame_Id{4,2,1}
	id := protocol.Frame_Id{4,2,2}
	state := Final_State{last=base,shown=base}
	testing.expect(t,arm_image(&state,id))
	for r in ([]protocol.Rect{{},{1,2,0,1},{0,3,1,1},{26,0,1,1},{1,1,0xffffffff,1},{1,1,1,0xffffffff}}) {
		testing.expect(t,!fill_image(&state,id,&s,src[:],&pair,base,r))
		testing.expect(t,a == {} && b == {} && !state.filled && pair.changed == {})
	}
	r := protocol.Rect{10,1,3,1}
	testing.expect(t,fill_image(&state,id,&s,src[:],&pair,base,r) && state.damage == r)
	// The first stage was never published. Even a request naming the
	// previously confirmed base must overwrite every abandoned pixel.
	newer := protocol.Frame_Id{4,2,3}
	testing.expect(t,arm_image(&state,newer) && state.shown == {})
	for &p in src { p = {22,33,44} }
	testing.expect(t,fill_image(&state,newer,&s,src[:],&pair,base,{1,2,1,1}))
	testing.expect(t,state.damage == {0,0,26,3})
	for p in a { testing.expect(t,p == pixel(abi.BGRX,src[0])) }
	for other in ([]protocol.Frame_Id{{},{4,2,2},{3,2,1},{4,1,1}}) {
		state = {last=base,shown=base}
		testing.expect(t,arm_image(&state,id) && fill_image(&state,id,&s,src[:],&pair,other,r))
		testing.expect(t,state.damage == {0,0,26,3})
	}
	state = {last=base,shown=base}
	pair.repair = {}
	testing.expect(t,arm_image(&state,id) && fill_image(&state,id,&s,src[:],&pair,base,r))
	testing.expect(t,state.damage == {0,0,26,3})
}

@(test)
repair_after_switch_leaves_the_host_debt_and_the_cursor_intact :: proc(t: ^testing.T) {
	W,H,P :: 307,289,311
	r := protocol.Rect{6,4,280,270}
	full := protocol.Rect{0,0,W,H}
	front,back: [P*H]u32
	for &px,i in front { px = u32(i+13) }
	for &px in back { px = 7 }
	s := Scanout{{W,H,P,abi.BGRX},back[:]}
	pair := Scanout_Pair{front=front[:],hidden=1}
	for skip in ([]protocol.Rect{{},{9,7,10,20},full}) {
		pair.repair = skip
		prepare_back(&pair,&s)
		testing.expect(t,!pair.back_ready)
	}
	pair.repair,pair.changed = r,{1,1,1,1}
	prepare_back(&pair,&s)
	testing.expect(t,!pair.back_ready)
	for px in back { if px != 7 { testing.expect(t,false); return } }
	pair.changed = {}
	pair.cursor.area = {24,16,1,1}
	pair.under[0][0] = 34
	prepare_back(&pair,&s)
	testing.expect(t,pair.back_ready && pair.repair == r && pair.changed == {})
	for px,i in back {
		x,y := u32(i%P),u32(i/P)
		inside := x >= r.x && x < r.x+r.width && y >= r.y && y < r.y+r.height
		if px != (front[i] if inside else 7) { testing.expect(t,false); return }
	}
	testing.expect(t,stage(&pair,&s,{289,21,1,1}))
	testing.expect(t,s.pixels[16*P+24] == 34)
	s.pixels[21*P+289] = 91
	reject :: proc "contextless" (d: abi.Display_Layout,r: protocol.Rect,resource: u32) -> bool { return false }
	accept :: proc "contextless" (d: abi.Display_Layout,r: protocol.Rect,resource: u32) -> bool {
		return resource == 1 && r == {6,4,284,270}
	}
	testing.expect(t,!commit(&pair,&s,reject))
	prepare_back(&pair,&s)
	testing.expect(t,s.pixels[21*P+289] == 91 && pair.repair == r && pair.changed != {})
	testing.expect(t,commit(&pair,&s,accept))
	testing.expect(t,!pair.back_ready && pair.hidden == 2 && pair.front[21*P+289] == 91)
	testing.expect(t,stage(&pair,&s,{9,1,1,1}))
	testing.expect(t,s.pixels[21*P+289] == 91)
}

@(test)
stationary_cursor_does_not_expand_clean_damage_or_lose_its_underlay :: proc(t: ^testing.T) {
	W,H,P :: 81,47,83
	accept :: proc "contextless" (d: abi.Display_Layout,r: protocol.Rect,resource: u32) -> bool { return true }
	arrow := protocol.Cursor_Update{protocol.CURSOR_ARROW,{4,3}}
	at_edge := protocol.Cursor_Update{protocol.CURSOR_ARROW,{W-1,H-1}}
	text := protocol.Cursor_Update{protocol.CURSOR_TEXT,{4,3}}
	hide := protocol.Cursor_Update{protocol.CURSOR_HIDE,{}}
	for format in ([]u32{abi.RGBX,abi.BGRX}) {
		back,front: [P*H]u32
		src: [W*H]protocol.RGB
		s := Scanout{{W,H,P,format},back[:]}
		pair := Scanout_Pair{front=front[:],hidden=1}
		state: Final_State
		for update,i in ([]protocol.Cursor_Update{arrow,arrow,arrow,arrow,text,text,at_edge,at_edge,hide,hide,arrow,{}}) {
			id := protocol.Frame_Id{1,3,u64(i+1)}
			prev, sprite := state.shown, pair.cursor
			r := protocol.Rect{70,31,5,2}
			if i == 2 { r = {4,3,7,6} } // Change even the pixels covered by opaque ink.
			for y in r.y..<r.y+r.height {
				for &px in src[y*W+r.x:][:r.width] { px = {u8(i+1),52,66} }
			}
			testing.expect(t,arm_image(&state,id))
			testing.expect(t,fill_image(&state,id,&s,src[:],&pair,prev,r))
			for px,j in s.pixels {
				if j%P < W && px != pixel(format,src[j/P*W+j%P]) { testing.expect(t,false); return }
			}
			testing.expect(t,switch_image(&state,&pair,&s,{.Switch,id,update}) == 0)
			overlay_cursor(&pair,&s)
			if i == 0 {
				testing.expect(t,pair.changed == {0,0,W,H})
			} else if sprite == pair.cursor {
				testing.expect(t,pair.changed == r)
			} else {
				all := cover(cover(r,sprite.area),pair.cursor.area)
				testing.expect(t,cover(pair.changed,all) == pair.changed)
			}
			// The alternate resource can only be repaired within the
			// previous and current damage. Check the resulting visible
			// pixels independently, including the clipped edge and pitch.
			c := pair.cursor
			for y in 0..<H {
				row: [W]protocol.RGB
				copy(row[:],src[y*W:][:W])
				render.cursor_row(c,0,u32(y),row[:])
				for px,x in row {
					if s.pixels[y*P+x] != pixel(format,px) { testing.expect(t,false); return }
				}
				testing.expect(t,s.pixels[y*P+W] == 0 && s.pixels[y*P+W+1] == 0)
			}
			testing.expect(t,commit(&pair,&s,accept))
			state.shown = id
		}
	}
}

@(test)
separated_transfers_keep_both_images_until_the_last_fence :: proc(t: ^testing.T) {
	// The callbacks model a 1920-wide target. No pixels are accessed
	// here. The staging tests above exercise the actual backing.
	old :: protocol.Rect{308,150,17,16}
	edit :: protocol.Rect{1151,496,25,19}
	first :: proc "contextless" (r: protocol.Rect,stride,resource: u32) -> bool {
		return r == old && stride == 1920 && resource == 1
	}
	fail :: proc "contextless" (r: protocol.Rect,stride,resource: u32) -> bool { return false }
	second :: proc "contextless" (d: abi.Display_Layout,r: protocol.Rect,resource: u32) -> bool {
		return r == edit && resource == 1
	}
	always :: proc "contextless" (d: abi.Display_Layout,r: protocol.Rect,resource: u32) -> bool { return true }
	never :: proc "contextless" (d: abi.Display_Layout,r: protocol.Rect,resource: u32) -> bool { return false }
	a,b := [1]u32{5},[1]u32{7}
	s := Scanout{{1920,1080,1920,abi.BGRX},a[:]}
	pair := Scanout_Pair{front=b[:],hidden=1,repair=old,changed=edit,back_ready=true}
	testing.expect(t,!commit(&pair,&s,always,fail))
	testing.expect(t,!commit(&pair,&s,never,first))
	testing.expect(t,pair.hidden == 1 && pair.repair == old && pair.changed == edit && pair.back_ready)
	testing.expect(t,s.pixels[0] == 5 && pair.front[0] == 7)
	testing.expect(t,commit(&pair,&s,second,first))
	testing.expect(t,pair.hidden == 2 && pair.repair == edit && pair.changed == {} && !pair.back_ready)
	testing.expect(t,s.pixels[0] == 7 && pair.front[0] == 5)
	// Overlapping changes, small gaps and a reset image need one upload.
	for r in ([]protocol.Rect{{1152,498,8,7},{1141,496,2,2},{0,0,1920,1080}}) {
		pair.repair,pair.changed = edit,r
		testing.expect(t,commit(&pair,&s,always,fail))
		testing.expect(t,pair.repair == r)
	}
}
