package compositor

import "os:protocol"

BEVEL_DEPTH :: 3

// One light above and to the left. Each planar side has one solid colour.
shade :: proc "contextless" (base, light: protocol.RGB, amount: int) -> protocol.RGB {
	result: protocol.RGB
	for &v,i in result {
		v = u8((int(base[i])*(256-amount)+int(light[i])*amount)/256)
	}
	return result
}

taskbar_row :: proc "contextless" (y: int) -> protocol.RGB {
	if y < 3 { return {137,163,185} }
	if y >= TASK_BAR_HEIGHT-3 { return {15,25,39} }
	return {49,68,89}
}

// Cut four straight, mitred facets around an untouched flat face.
// Exchange opposite colours for a recessed control.
bevel :: proc "contextless" (pixels: []protocol.RGB, width: int, base: protocol.RGB, inset: bool) {
	button_bevel(pixels,width,len(pixels)/width,width,base,inset)
}

button_bevel :: proc "contextless" (pixels: []protocol.RGB, width,height,stride: int, base: protocol.RGB, inset: bool) {
	ice :: protocol.RGB{222,246,255}
	shadow :: protocol.RGB{4,13,25}
	top,left := shade(base,ice,140),shade(base,ice,90)
	bottom,right := shade(base,shadow,210),shade(base,shadow,154)
	if inset { top,bottom,left,right = bottom,top,right,left }
	cut_edges(pixels,width,height,stride,top,left,bottom,right)
}

// A control is a subrectangle of the retained image. Keep the row stride
// separate from its width so every edge stays in trusted frame pixels.
cut_edges :: proc "contextless" (pixels: []protocol.RGB, width, height, stride: int,
                                 top,left,bottom,right: protocol.RGB) {
	for d in 0..<BEVEL_DEPTH {
		for x in d..<width-d {
			pixels[d*stride+x] = top
			pixels[(height-1-d)*stride+x] = bottom
		}
		for y in d+1..<height-1-d {
			pixels[y*stride+d] = left
			pixels[y*stride+width-1-d] = right
		}
	}
}

// The frame, controls and content share one clipping and presentation
// boundary. Cut both bevels entirely from the trusted frame margins.
draw_window_frame :: proc "contextless" (image: []protocol.RGB, area: protocol.Rect, slot: int, paper,accent: protocol.RGB,
                                         restore: bool, pressed: Window_Command) {
	w,h := int(area.width),int(area.height)
	// A single cap runs into both side rails. Use the title surface all
	// the way around the opening, also when this window loses focus.
	rim :: FRAME_EDGE-BEVEL_DEPTH
	#assert(rim > BEVEL_DEPTH)
	left := shade(paper,{222,246,255},90)
	bottom,right := shade(paper,{4,13,25},210),shade(paper,{4,13,25},154)
	cut_edges(image,w,h,w,accent,left,bottom,right)
	for y in FRAME_HEADER-BEVEL_DEPTH..<h-BEVEL_DEPTH {
		if y >= h-rim {
			for &p in image[y*w+BEVEL_DEPTH:][:w-2*BEVEL_DEPTH] { p = paper }
		} else {
			for x in BEVEL_DEPTH..<rim {
				image[y*w+x],image[(y+1)*w-1-x] = paper,paper
			}
		}
	}
	// The inner light is reversed, leaving the entire content rectangle intact.
	opening :: FRAME_HEADER-BEVEL_DEPTH
	cut_edges(image[opening*w+rim:],w-2*rim,h-opening-rim,w,bottom,right,accent,left)

	r := title_buttons(area.width)
	face :: protocol.RGB{64,88,111}
	ink :: protocol.RGB{239,246,253}
	for k in 0..<3 {
		center := Point{r.x+u32(k*TITLE_STEP+TITLE_STEP/2),r.y+r.height/2}
		inset := pressed != .None && title_hit(slot,{area.width,area.height},center) == pressed
		offset := (int(center[1])-TITLE_SIDE/2)*w+int(center[0])-TITLE_SIDE/2
		button := image[offset:]
		for row in 0..<TITLE_SIDE {
			for &p in button[row*w:][:TITLE_SIDE] { p = face }
		}
		button_bevel(button,TITLE_SIDE,TITLE_SIDE,w,face,inset)
		shift := 1 if inset else 0
		for y in 0..<14 {
			at := (TITLE_SIDE/2-7+y+shift)*w+TITLE_SIDE/2-7+shift
			for &pixel,x in button[at:][:14] {
				mark := false
				switch k {
				case 0: mark = y == 10 || y == 11
				case 1:
					if restore {
						// Two overlapping outlines, with the front square opaque.
						if x < 10 && y >= 4 { mark = x < 2 || x >= 8 || y < 6 || y >= 12 }
						else { mark = x >= 4 && y < 10 && (x < 6 || x >= 12 || y < 2 || y >= 8) }
					} else { mark = x < 2 || x >= 12 || y < 2 || y >= 12 }
				case 2: mark = abs(x-y) <= 1 || abs(x+y-13) <= 1
				}
				if mark { pixel = ink }
			}
		}
	}
}
