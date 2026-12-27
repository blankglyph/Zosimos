#+build !freestanding
package display

import "core:slice"
import "core:testing"
import "os:abi"
import "os:protocol"

// Pin the copy independently of stopped_notice. These are display requests.
// The display never paints Park or Retry. Standby is a paired-kit path.
Notice_Example :: struct {
	reason: protocol.Stopped,
	action: protocol.Recovery_Action,
	title, instruction: string,
}
NOTICE_WARNING :: "Resetting the VM can lose unsaved changes."
NOTICE_WAIT :: "Stopping desktop services..."
NOTICE_RETRY :: "Press and release F12 to retry the desktop."
NOTICE_NEXT :: "Press and release F12 for the next step."
NOTICE_CONFIRM :: "Press F11 to confirm desktop recovery."
NOTICE_RESTORE :: "Restoring the desktop..."
NOTICE_DISABLED :: "Keyboard unavailable" when abi.OFFLINE_KIT else "Keyboard driver stopped"
NOTICE_SPARE :: Notice_Example{.Standby, .Offer, "Keyboard driver stopped",
                              "Press and release F12 to use the spare keyboard."}
NOTICE_EXAMPLES :: [?]Notice_Example{
	{.Input,   .Freeze,  "Keyboard service stopped", NOTICE_WAIT},
	{.Input,   .Offer,   "Keyboard service stopped", NOTICE_RETRY},
	{.Input,   .Resume,  "Keyboard service stopped", NOTICE_RESTORE},
	{.Scene,   .Freeze,  "Compositor stopped", NOTICE_WAIT},
	{.Scene,   .Offer,   "Compositor stopped", NOTICE_RETRY},
	{.Scene,   .Resume,  "Compositor stopped", NOTICE_RESTORE},
	{.Desktop, .Freeze,  "Desktop supervisor stopped", NOTICE_WAIT},
	{.Desktop, .Offer,   "Desktop supervisor stopped", NOTICE_RETRY},
	{.Desktop, .Resume,  "Desktop supervisor stopped", NOTICE_RESTORE},
	{.Standby, .Freeze,  "Keyboard driver stopped", "Checking the standby keyboard..."},
	NOTICE_SPARE,
	{.Standby, .Offer_Local, "Keyboard driver stopped", NOTICE_NEXT},
	{.Standby, .Confirm, "Keyboard driver stopped", "Press F11 to confirm the spare keyboard."},
	{.Input,   .Offer_Local, "Keyboard service stopped", NOTICE_NEXT},
	{.Input,   .Confirm, "Keyboard service stopped", NOTICE_CONFIRM},
	{.Scene,   .Offer_Local, "Compositor stopped", NOTICE_NEXT},
	{.Scene,   .Confirm, "Compositor stopped", NOTICE_CONFIRM},
	{.Desktop, .Offer_Local, "Desktop supervisor stopped", NOTICE_NEXT},
	{.Desktop, .Confirm, "Desktop supervisor stopped", NOTICE_CONFIRM},
	{.Standby, .Resume,  "Keyboard driver stopped", NOTICE_RESTORE},
	{.Keyboard, .Disable, NOTICE_DISABLED, "Input is disabled for this boot."},
}

NOTICE_FONT :: #load("../../user/console/ascii.bin", string)
NOTICE_GUARD :: u32(0xdead_beef)
#assert(len(NOTICE_FONT) == 95*13*28)
#assert(protocol.WINDOW_WIDTH == 660 && protocol.WINDOW_HEIGHT == 344)

// One reference row at a time, including the margins, gaps and pitch.
// Decode the original mask in text order, without the display pixel helper.
notice_matches :: proc(s: Scanout, example: Notice_Example) -> (ok: bool, x,y: int) {
	w,h,pitch := int(s.layout.width),int(s.layout.height),int(s.layout.stride)
	font := NOTICE_FONT
	ink: [256]u32
	for &word,a in ink {
		r := u32((14*(255-a)+234*a)/255)
		g := u32((21*(255-a)+234*a)/255)
		b := u32((32*(255-a)+234*a)/255)
		if s.layout.format == abi.BGRX { r,b = b,r }
		word = r | g<<8 | b<<16
	}
	row := make([]u32,pitch)
	defer delete(row)
	for &p,i in row { p = ink[0] if i < w else NOTICE_GUARD }
	lines := [3]string{example.title,example.instruction,NOTICE_WARNING}
	// The centered block has three 28-pixel lines and two 20-pixel gaps.
	top := (h-124)/2
	for y in 0..<h {
		dy := y-top
		text := 0 <= dy && dy < 124 && dy%48 < 28
		if text {
			line := lines[dy/48]
			left := (w-13*len(line))/2
			if len(line)*13 > w { return false,0,y }
			for x in 0..<len(line)*13 {
				c := line[x/13]
				start := (int(c)-32)*28 + dy%48
				row[left+x] = ink[font[13*start+x%13]]
			}
		}
		got := s.pixels[y*pitch:][:pitch]
		if !slice.equal(row,got) {
			for p,x in got { if p != row[x] { return false,x,y } }
		}
		if text && dy%48 == 27 {
			for &p in row[:w] { p = ink[0] }
		}
	}
	return true,0,0
}

@(test)
notice_frames_match_at_minimum_and_larger_sizes :: proc(t: ^testing.T) {
	for d in ([?]abi.Display_Layout{
		{660,344,660,abi.RGBX}, {660,344,667,abi.BGRX},
		{661,345,672,abi.RGBX}, // asymmetric rounding and row padding
		{800,400,800,abi.RGBX}, {1280,720,1288,abi.BGRX},
		{1920,1080,1920,abi.BGRX}, // paired scanout
	}) {
		n := int(d.stride*d.height)
		backing := make([]u32,n+2)
		defer delete(backing)
		for &p in backing { p = NOTICE_GUARD }
		s := Scanout{d,backing[1:n+1]}
		// Repaint the same surface. No prior instruction may remain visible.
		for e in NOTICE_EXAMPLES {
			if !testing.expectf(t,stopped_notice(&s,u8(e.reason),e.action),
			                    "rejected %v %v on %v",e.reason,e.action,d) { return }
			ok,x,y := notice_matches(s,e)
			if !testing.expectf(t,ok,"%v %v on %v differs at (%d,%d)",e.reason,e.action,d,x,y) { return }
			testing.expect(t,backing[0] == NOTICE_GUARD && backing[n+1] == NOTICE_GUARD)
		}
	}
}

@(test)
notice_glyphs_have_visible_strokes :: proc(t: ^testing.T) {
	// A matching blank font would make a pixel comparison pass. In this
	// 13x28 face even the period has six bright pixels and a solid core.
	font := transmute([]u8)NOTICE_FONT
	for e in NOTICE_EXAMPLES {
		for text in ([3]string{e.title,e.instruction,NOTICE_WARNING}) {
			testing.expect(t,len(text) > 0 && 13*len(text) <= protocol.WINDOW_WIDTH)
			for c in transmute([]u8)text {
				if !testing.expect(t,c >= ' ' && c <= '~') { return }
				at := (int(c)-32)*364
				bright,peak := 0,u8(0)
				for a in font[at:at+364] {
					peak = max(peak,a)
					if 14+220*int(a)/255 >= 200 { bright += 1 }
				}
				if c == ' ' { testing.expect(t,peak == 0); continue }
				testing.expectf(t,bright >= 6 && peak == 255,"faint glyph %c in %q",c,text)
			}
		}
	}
}

@(test)
notice_rejects_incomplete_surfaces_before_painting :: proc(t: ^testing.T) {
	data := make([]u32,660*344)
	defer delete(data)
	for &p in data { p = NOTICE_GUARD }
	for d in ([?]abi.Display_Layout{
		{659,344,660,abi.RGBX}, {660,343,660,abi.BGRX},
		{660,344,659,abi.RGBX}, {660,344,660,0},
		{660,344,661,abi.RGBX}, // no room for the stated pitch
	}) {
		s := Scanout{d,data}
		testing.expectf(t,!stopped_notice(&s,u8(protocol.Stopped.Standby),.Offer),"accepted %v",d)
	}
	s := Scanout{{660,344,660,abi.RGBX},data[:len(data)-1]}
	testing.expect(t,!stopped_notice(&s,u8(protocol.Stopped.Scene),.Freeze))
	for p,i in data {
		if !testing.expectf(t,p == NOTICE_GUARD,"invalid layout changed word %d",i) { return }
	}
}

@(test)
notice_comparison_detects_damaged_frames :: proc(t: ^testing.T) {
	data := make([]u32,667*344)
	defer delete(data)
	for &p in data { p = NOTICE_GUARD }
	s := Scanout{{660,344,667,abi.BGRX},data}
	e := NOTICE_SPARE
	testing.expect(t,stopped_notice(&s,u8(e.reason),e.action))
	matches,_,_ := notice_matches(s,e)
	testing.expect(t,matches)
	wrong := e
	wrong.instruction = "Press and release F11 to use the spare keyboard."
	matches,_,_ = notice_matches(s,wrong)
	testing.expect(t,!matches)
	// Stale margin, pitch damage, then a clipped bright stroke in
	// each line. Find the strokes in the actual image.
	for at in ([2]int{0,660}) {
		data[at] ~= 1
		ok,x,y := notice_matches(s,e)
		testing.expect(t,!ok && x == at && y == 0)
		data[at] ~= 1
	}
	for top in ([3]int{110,158,206}) {
		found := false
		for i in top*667..<(top+28)*667 {
			if data[i] != 0xeaeaea { continue }
			data[i] = data[0]
			ok,x,y := notice_matches(s,e)
			testing.expect(t,!ok && x == i%667 && y == i/667)
			data[i] = 0xeaeaea
			found = true
			break
		}
		testing.expect(t,found)
	}
	matches,_,_ = notice_matches(s,e)
	testing.expect(t,matches)
}
