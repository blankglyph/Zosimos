#+build freestanding
package compositor

import "os:abi"
import "os:render"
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
		require(render.append_layer(job,{area=area,offset=u32(offset)}))
		pixels := floating.storage[offset:][:area.width*area.height]
		for &p in pixels { p = paper }
		return pixels
	}

	// Use the same proposed state for the title icon and the checkpoint.
	frame_normal :: proc "contextless" (w: ^Live_Window, area: protocol.Rect) -> protocol.Rect {
		if w.toggle && area == outer_grid(w.geometry.desired) {
			return w.before if w.normal == {} else {}
		}
		return w.normal
	}

	// These pixels belong to the retained frame. They share its clipping,
	// stacking and switch ticket, without another allocation or layer.
	draw_title_buttons :: proc "contextless" (i: int, a: protocol.Rect, image: []protocol.RGB, ink,paper: protocol.RGB) {
		r := title_buttons(a.width,.Application if i == CLIENT_INDEX else .Terminal)
		restore := frame_normal(&floating.windows[i],a) != {}
		for k in 0..<3 {
			for y in 0..<16 {
				at := (int(r.y+r.height/2)-8+y)*int(a.width)+int(r.x)+k*TITLE_STEP+TITLE_STEP/2-8
				for &pixel,x in image[at:][:16] {
					mark := false
					switch k {
					case 0: mark = y == 12 || y == 13
					case 1:
						if restore {
							// Two overlapping outlines, with the front square opaque.
							if x < 12 && y >= 4 { mark = x < 2 || x >= 10 || y < 6 || y >= 14 }
							else { mark = x >= 4 && y < 12 && (x < 6 || x >= 14 || y < 2 || y >= 10) }
						} else { mark = x < 2 || x >= 14 || y < 2 || y >= 14 }
					case 2: mark = abs(x-y) <= 1 || abs(x+y-15) <= 1
					}
					pixel = ink if mark else paper
				}
			}
		}
	}

	// Freeze once, before arming the worker. A worker retry retains this
	// candidate and these pixels. Only the replacement ticket can confirm it.
	stage_tasks :: proc "contextless" (surfaces: []Surface) {
		t := &strip.flight
		t^ = {order=floating.members.order,front=floating.members.order[0],guide=strip.guide}
		strip.flight_focus = 0
		base :: protocol.GRID_WINDOWS*protocol.GRID_CAPACITY+4096
		step :: TASK_WIDTH*term.CELL_H
		#assert(base+4*step+20*term.CELL_W*term.CELL_H <= protocol.SCENE_PIXELS)
		count := FLOATING_LIMIT if surfaces[CLIENT_INDEX].visible else protocol.GRID_WINDOWS
		for &w,i in floating.windows {
			s := surfaces[i]
			if !s.visible || w.geometry.window == 0 {
				continue
			}
			f := &t.frames[i]
			f^ = {w.geometry.window,s.area,frame_normal(&w,s.area)}
			active := indicators[i] == .Focused || indicators[i] == .Retry_Shell
			ink,paper := protocol.RGB{229,238,248},protocol.RGB{44,60,80}
			if active { strip.flight_focus = i+1; ink,paper = {9,39,48},{104,221,207} }
			if w.parked {
				t.parked |= task_bit(i)
				ink,paper = {186,205,227},{25,37,54}
			}
			if strip.highlight == f.id { ink,paper = {23,30,42},{255,190,82} }
			line := task_line(strip_button(floating.extent,count,i),base+i*step,paper)
			task_text(line,1,"3 App" if i == CLIENT_INDEX else ("1 Terminal" if i == 0 else "2 Terminal"),ink,paper)
			if w.parked { task_text(line,13,"- Minimized",ink,paper) }
		}
		plan,ok := strip_plan(floating.extent,count)
		require(ok && base+plan.pixels <= len(floating.storage))
		// Keep recovery instructions visible even when every view is parked.
		if t.frames != {} && scene_cue.state != .Normal && scene_cue.state != .Unavailable {
			bg := protocol.RGB{23,37,53}
			line := task_line(plan.hint,base+(count+2)*step,bg)
			task_text(line,0,point_title(scene_cue.state),{227,235,249},bg)
		}
		if surfaces[0].area == {} && surfaces[1].area == {} && surfaces[CLIENT_INDEX].area == {} {
			// A full menu redraw must keep the empty-desktop action visible.
			a := reopen_area(floating.extent)
			task_text(task_line(a,base,BACKGROUND),0,REOPEN_LABEL,{234,234,234},BACKGROUND)
		}
		stage_start(base+count*step)
		panel.flight = 0
		if panel.request.mode != .None {
			panel.flight = panel.sequence
			show_panel(base+count*step,plan.guide)
		} else if strip.guide && start_menu.flight == .Closed {
			a := plan.guide
			bg := protocol.RGB{23,37,53}
			task_text(task_line(a,base+count*step,bg),2,TASK_GUIDE,{227,235,249},bg)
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
		return listed_windows(&floating.members,strip.shown.frames[:],strip.history)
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
		confirm_start()
		confirm_panel(k)
		if scene_app.turn.correction { return }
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
				retire_place(&scene_point,i,f.area,u64(rt.monotonic_ns()))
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
		if i == CLIENT_INDEX {
			a = client_maximum(g.extent) if w.normal == {} else fit_client(w.normal,g.extent)
		}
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
		for &w,i in floating.windows {
			g := &w.geometry
			if g.window == 0 { continue }
			g.extent = task_extent(floating.extent,strip.guide)
			a := task_fit(outer_grid(g.confirmed),g.extent)
			if i == CLIENT_INDEX {
				a = client_maximum(g.extent) if w.normal != {} else fit_client(outer_grid(g.confirmed),g.extent)
			} else if w.normal != {} { a = task_maximum(w.normal,g.extent) }
			require(a != {} && preview_geometry(g,inner_grid(a),true))
		}
	}
}
