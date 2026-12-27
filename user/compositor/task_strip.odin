#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import term "os:terminal"
import rt "os:native"

when abi.OFFLINE_KIT {
	strip: struct {
		guide: bool,
		highlight, remember: Window_Id,
		history: Task_History,
		shown_focus, flight_focus: int,
		flight, shown, recovery: Task_Layout,
		sent: Task_List,
		changed_at: u64,
	}

	// Use the same font as the terminals, without borrowing client pixels.
	task_text :: proc "contextless" (pixels: []protocol.RGB, x: int, text: string, ink,paper: protocol.RGB) {
		font := term.FONT
		for c,i in text {
			base := int(c-' ')*term.CELL_W*term.CELL_H
			for y in 0..<term.CELL_H {
				at := y*(len(pixels)/term.CELL_H)+(x+i)*term.CELL_W
				for &p,j in pixels[at:][:term.CELL_W] {
					weight := int(font[base+y*term.CELL_W+j])
					for &channel,k in p {
						channel = u8((int(ink[k])*weight+int(paper[k])*(255-weight))/255)
					}
				}
			}
		}
	}

	task_line :: proc "contextless" (area: protocol.Rect, offset: int, paper: protocol.RGB) -> []protocol.RGB {
		job := &floating.job
		job.layers[job.count] = {area=area,offset=u32(offset)}
		job.count += 1
		pixels := floating.storage[offset:][:area.width*area.height]
		for &p in pixels { p = paper }
		return pixels
	}

	// Freeze once, before arming the worker. A worker retry retains this
	// candidate and these pixels. Only the replacement ticket can confirm it.
	stage_tasks :: proc "contextless" (surfaces: []Surface) {
		t := &strip.flight
		t^ = {front=u8(floating.front),guide=strip.guide}
		strip.flight_focus = 0
		base :: protocol.GRID_WINDOWS*protocol.GRID_CAPACITY+4096
		step :: TASK_WIDTH*term.CELL_H
		#assert(base+4*step+20*term.CELL_W*term.CELL_H <= protocol.SCENE_PIXELS)
		for &w,i in floating.windows {
			s := surfaces[i]
			if !s.visible || w.geometry.window == 0 {
				continue
			}
			f := &t.frames[i]
			f^ = {w.geometry.window,s.area,w.normal}
			if w.toggle && s.area == outer_grid(w.geometry.desired) {
				f.normal = w.before if w.normal == {} else {}
			}
			active := indicators[i] == .Focused || indicators[i] == .Retry_Shell
			ink,paper := protocol.RGB{229,238,248},protocol.RGB{44,60,80}
			if active { strip.flight_focus = i+1; ink,paper = {9,39,48},{104,221,207} }
			if w.parked {
				t.parked |= task_bit(i)
				ink,paper = {186,205,227},{25,37,54}
			}
			if strip.highlight == f.id { ink,paper = {23,30,42},{255,190,82} }
			line := task_line(task_area(floating.extent,i),base+i*step,paper)
			task_text(line,1,"1 Terminal" if i == 0 else "2 Terminal",ink,paper)
			if w.parked { task_text(line,13,"- Minimized",ink,paper) }
			else if active {
				task_text(line,12,">  Min  Max" if f.normal == {} else ">  Min  Back",ink,paper)
			} else { task_text(line,15,"Alt+Tab",ink,paper) }
			task_text(line,26,"X",ink,paper)
		}
		if t.frames != {} {
			hint := task_area(floating.extent,1)
			hint.x += hint.width+TASK_GAP
			hint.width = 20*term.CELL_W
			bg := protocol.RGB{23,37,53}
			label := "Alt+Tab Ctrl+Space H"
			// Keep invitations visible even when every view is parked.
			if scene_cue.state != .Normal && scene_cue.state != .Unavailable { label = point_title(scene_cue.state) }
			task_text(task_line(hint,base+4*step,bg),0,label,{227,235,249},bg)
		}
		if strip.guide {
			a := task_area(floating.extent,0)
			a.width *= 2
			a.y -= term.CELL_H
			bg := protocol.RGB{23,37,53}
			task_text(task_line(a,base+2*step,bg),2,TASK_GUIDE,{227,235,249},bg)
		}
	}

	requested_parking :: proc "contextless" () -> u8 {
		mask: u8
		for w,i in floating.windows {
			if w.parked { mask |= task_bit(i) }
		}
		return mask
	}

	active_tasks :: proc "contextless" () -> Task_List {
		list: Task_List
		for f,i in strip.shown.frames {
			if f.id != floating.windows[i].geometry.window { continue }
			list.ids[i] = f.id
			if int(strip.history.recent) == i+1 { list.recent = f.id }
		}
		return list
	}

	send_tasks :: proc "contextless" () {
		if scene_focus <= 0 || floating.factory <= 0 { return }
		list := active_tasks()
		if strip.sent == list { return }
		buf := transmute([size_of(list)]u8)list
		if rt.request(scene_focus,protocol.INPUT_FOCUS,string(buf[:])) == 0 { strip.sent = list }
	}

	confirm_tasks :: proc "contextless" (k: ^Keyboard, surfaces: []Surface) {
		t := strip.flight
		// A failed or still unbound client cannot supply a checkpoint.
		complete := true
		for f,i in t.frames {
			w := &floating.windows[i]
			if f.id == 0 && surfaces[i].area != {} { complete = false }
			if f.id != 0 && w.toggle && f.area == outer_grid(w.geometry.confirmed) && f.normal != w.normal {
				w.normal,w.toggle = f.normal,false
			}
			if f.id != 0 && f.id == strip.remember && k.target == i+1 && t.parked & task_bit(i) == 0 {
				activate_task(&strip.history,i)
				strip.remember = 0
			}
			if (strip.shown.parked ~ t.parked) & task_bit(i) != 0 {
				scene_point.vacated[i] = f.area
				scene_point.confirmed_at[i] = u64(rt.monotonic_ns())
			}
		}
		t.history,t.revision = strip.history,strip.shown.revision
		if strip.flight_focus != strip.shown_focus {
			strip.changed_at,strip.shown_focus = u64(rt.monotonic_ns()),strip.flight_focus
		}
		if t != strip.shown {
			strip.changed_at = u64(rt.monotonic_ns())
			t.revision = floating.serial
			strip.shown = t
			if complete { require(rt.set_ready(SOURCE,true) == 0) }
		}
		send_tasks()
	}

	change_maximum :: proc "contextless" (i: int) {
		w := &floating.windows[i]
		g := &w.geometry
		if g.window == 0 || w.parked || g.dragging || g.active != {} || g.confirmed != g.desired || w.toggle { return }
		w.before = outer_grid(g.confirmed)
		a := task_maximum(w.before,g.extent) if w.normal == {} else task_fit(w.normal,g.extent)
		if a == {} || !preview_geometry(g,inner_grid(a),true) { resize_notice(i,.Capacity); return }
		w.toggle,floating.dirty = true,true
	}

	// Expanding keyboard help reserves one more row on the same output.
	// Both work areas fit every admitted image. Reproject parked frames too.
	change_guide :: proc "contextless" () {
		for w in floating.windows {
			g := w.geometry
			if g.dragging || g.active != {} || g.desired != g.confirmed || w.toggle { return }
		}
		strip.guide,floating.dirty = !strip.guide,true
		for &w in floating.windows {
			g := &w.geometry
			if g.window == 0 { continue }
			g.extent = task_extent(floating.extent,strip.guide)
			a := task_fit(outer_grid(g.confirmed),g.extent)
			if w.normal != {} { a = task_maximum(w.normal,g.extent) }
			require(a != {} && preview_geometry(g,inner_grid(a),true))
		}
	}
}
