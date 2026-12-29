package compositor

import "os:abi"
import "os:protocol"
import "os:render"
import term "os:terminal"

// Private to the service and the live scene. One outstanding collection.
// Each reply refers to the same ordered prefix, never to a later position.
POINT_VERSION :: 8
// 0 relative, 1 tablet range, 2 display-pixel scale on the same tablet.
POINT_CONSOLE :: 2
POINT_TURN :: 6
POINT_LIMIT_NS :: 100_000_000
Point_Sample :: struct {
	change: protocol.Pointer_Change,
	time_ns: u64,
}
Point_Question :: struct {
	version, count, absolute, reset: u32,
	ticket: u64,
	cue: Pointer_Cue,
	samples: [POINT_TURN]Point_Sample,
	// Bit i cancels before sample i. Bit count is after the last
	// sample. An idle hold can thus end without another device event.
	escapes: u32,
}
#assert(POINT_TURN < 32)
Point_Receipt :: struct {
	ticket: u64,
	frames: u32, // Only individually accepted primary frame presses.
}
Point_Result :: struct {
	pixel: Point,
	hit: Pointer_Hit,
	slot: u32, // one based
	command: Window_Command,
}
Point_Answer :: struct {
	version, count: u32,
	ticket, revision: u64,
	shown: Pointer_Cue,
	origins: [protocol.GRID_WINDOWS]Point,
	windows: [protocol.GRID_WINDOWS]Window_Id,
	results: [POINT_TURN]Point_Result,
	sizes: [protocol.GRID_WINDOWS]protocol.Extent,
	mappings: [protocol.GRID_WINDOWS]u64,
}
#assert(size_of(Point_Question) == 144 && size_of(Point_Answer) == 392)
#assert(size_of(Point_Question) <= size_of(abi.Payload))
#assert(size_of(Point_Answer) <= size_of(abi.Payload))

// Input owner. Retain reports while a slow controller is considering a
// previous question. No application can supply a target or a coordinate.
Point_Stream :: struct {
	recovery: Point_Recovery,
	samples: [64]Point_Sample,
	epochs: [64][protocol.GRID_WINDOWS]u64,
	scroll: [64]u8, // Per-report opt-in mask at receipt.
	buttons: [3]bool,
	primary: bool, // At the tail, including unresolved reports.
	head, count, issued: int,
	ticket: u64,
	deadline: int,
	absolute, announced, reset, window: bool,
	capture: enum u8 { Free, Armed, Active },
	selection: Window_Id,
	generations: [protocol.GRID_WINDOWS]u64,
	frame_down: bool, // At the last accepted prefix.
	escape_before: [64]bool,
	escape_tail: bool,
	asked: u32, // Escapes in the outstanding question.
	asked_reset: bool, // It is also the first to report a loss.
}

// Only a selection not yet taken by the desktop can be cancelled here.
// Restore the old reader only if it remains eligible for typing.
cancel_point_selection :: proc "contextless" (s: ^Input_Service, blur := false) {
	// Blur already discarded the cycle queue. Its untaken step can
	// still own a suspension without occupying the shortcut field.
	if s.action != .Point_Window && !(blur && (s.action == .Toggle_Focus ||
	   s.action == .None && s.suspended != 0)) { return }
	s.action, s.changed = .None, true
	s.peer_only, s.reactivate = false,false
	s.active = s.suspended != 0 && s.suspended == s.generation && s.focused && !s.paused && !s.lost && s.retry == .None
	s.suspended = 0
}

// An Escape before the first button change belongs to the hold the scene
// may still know. One after a release or a fresh press never does. Carry it
// over loss without replaying any sample. The outstanding question may never
// have arrived, so count its Escapes too. A repeated one changes nothing.
cancel_before_loss :: proc "contextless" (p: ^Point_Stream) -> bool {
	if !p.frame_down && !p.reset && !p.asked_reset { return false }
	for i in 0..<p.count {
		at := (p.head+i)%len(p.samples)
		if p.escape_before[at] || p.asked & (u32(1)<<uint(i)) != 0 { return true }
		e := p.samples[at].change
		if e.kind == 1 && e.code == protocol.POINTER_LEFT && (e.value == 0 || !p.frame_down) { return false }
	}
	return p.escape_tail || p.asked & (u32(1)<<uint(p.count)) != 0
}

withdraw_points :: proc "contextless" (p: ^Point_Stream) {
	cancel := cancel_before_loss(p)
	p.capture = .Free
	p.head, p.count, p.issued, p.deadline = 0, 0, 0, 0
	p.reset, p.selection = true, 0
	p.buttons, p.primary = {},false
	p.frame_down, p.escape_tail, p.escape_before = false,cancel,{}
	p.asked, p.asked_reset = 0,false
}

// A fresh press can start a new interval. Its release and all later
// renewals can only continue that interval, even after a fast recovery.
capture_answer :: proc "contextless" (p: ^Point_Stream, signal: int, ready: bool) -> int {
	if !ready || !p.window || !p.announced || p.absolute || p.recovery.cue.state != .Normal {
		p.capture = .Free
		return signal
	}
	if signal == abi.HOST_ARM {
		p.capture = .Armed
	} else if (signal == abi.HOST_CHECK || signal == abi.HOST_CHECK_NEXT) && p.capture != .Free {
		p.capture = .Active
	} else {
		return signal
	}
	return signal | abi.HOST_ALLOW
}

accept_points :: proc "contextless" (p: ^Point_Stream, mode: int, m: ^abi.Message, now: int, g: ^Input_Group = nil) -> bool {
	if m.op != protocol.POINTER_READ || mode < 0 || mode > 1 || now <= 0 { return false }
	if !p.announced {
		if m.length != 0 { return false }
		p.announced, p.absolute = true, mode == 1
		return true
	}
	step :: size_of(protocol.Pointer_Change)
	if (mode == 1) != p.absolute || m.length == 0 || m.length > len(m.bytes) || m.length%step != 0 { return false }
	n := int(m.length)/step
	if n > len(p.samples)-p.count { return false }
	for i in 0..<n {
		e: protocol.Pointer_Change
		copy((cast(^[step]u8)&e)[:],m.bytes[i*step:][:step])
		if !protocol.valid_change(p.absolute,e) { return false }
		at := (p.head+p.count+i)%len(p.samples)
		p.samples[at] = {e,u64(now)}
	}
	// Keep every cancellation between samples, even when a full ring
	// leaves no space for a synthetic report. Never mutate an issued turn.
	for i in 0..<n {
		p.escape_before[(p.head+p.count+i)%len(p.samples)] = i == 0 && p.escape_tail
	}
	p.escape_tail = false
	// Establish dependencies atomically with publication, before waiting
	// for collection. Recovery traffic is only used to reconcile buttons.
	if g != nil && p.recovery.cue.state == .Normal {
		for i in 0..<n {
			at := (p.head+p.count+i)%len(p.samples)
			p.scroll[at] = 0
			for s, slot in g.targets {
				if s.reader == nil { continue }
				p.epochs[at][slot] = s.reader.epoch
				if s.reader.scroll { p.scroll[at] |= 1<<uint(slot) }
			}
			e := p.samples[at].change
			button := e.kind == 1 && e.code == protocol.POINTER_LEFT
			press := button && e.value == 1 && !p.primary
			track := p.primary && (button && e.value == 0 || e.kind != 1 && e.code < 2)
			if button { p.primary = e.value == 1 }
			s := &g.targets[g.selected]
			if !s.active || s.reader == nil || s.reader.epoch == max(u64) { continue }
			w := &s.reader.wait
			point := u8(at+1)
			if press { w.press, w.text = point,point }
			if press || track || e.kind == 2 && e.code == protocol.POINTER_WHEEL {
				w.scroll = point
			}
		}
	}
	// Publish the whole packet only after its last change passes.
	p.count += n
	return true
}

// The unresolved press behind the button now held, as a one-based slot.
// Zero if the button is up or its press already has an answer. No reader
// is involved, so a new one cannot make this forget the press.
undecided_press :: proc "contextless" (p: ^Point_Stream) -> u8 {
	down, point := p.buttons[0], 0
	for i in 0..<p.count {
		at := (p.head+i)%len(p.samples)
		e := p.samples[at].change
		if e.kind != 1 || e.code != protocol.POINTER_LEFT || down == (e.value == 1) { continue }
		down = !down
		point = at+1 if down else 0
	}
	return u8(point)
}

point_ready :: proc "contextless" (p: ^Point_Stream) -> bool {
	return p.issued == 0 && p.deadline == 0 && (p.reset || p.count > 0 || p.escape_tail)
}

// Start the bound at receipt, including time waiting to be collected.
// A reset-only question has no sample, so retain its own response bound.
point_due :: proc "contextless" (p: ^Point_Stream) -> int {
	if p.count == 0 { return p.deadline }
	due := min(int(p.samples[p.head].time_ns),max(int)-POINT_LIMIT_NS)+POINT_LIMIT_NS
	return due if p.deadline == 0 else min(due,p.deadline)
}

ask_scene :: proc "contextless" (p: ^Point_Stream, g: ^Input_Group, now: int, out: ^Point_Question) -> bool {
	if g.desktop <= 0 || g.scene <= 0 || !point_ready(p) || p.ticket == max(u64) { return false }
	due := point_due(p)
	if due != 0 && now >= due { return false }
	p.ticket += 1
	// A shorter turn must not change the packet layout.
	turn :: #config(INPUT_SCENE_LIMIT, POINT_TURN)
	#assert(turn >= 1 && turn <= POINT_TURN)
	p.issued = min(turn,p.count)
	p.deadline = due if due != 0 else min(now,max(int)-POINT_LIMIT_NS)+POINT_LIMIT_NS
	for s, i in g.targets { p.generations[i] = s.generation }
	out^ = {version=POINT_VERSION,count=u32(p.issued),absolute=u32(p.absolute),reset=u32(p.reset),ticket=p.ticket,cue=p.recovery.cue}
	if p.absolute && p.window { out.absolute = POINT_CONSOLE }
	for i in 0..=p.issued {
		marker := &p.escape_tail if i == p.count else &p.escape_before[(p.head+i)%len(p.samples)]
		if marker^ {
			out.escapes |= u32(1)<<uint(i)
			marker^ = false
		}
	}
	for i in 0..<p.issued { out.samples[i] = p.samples[(p.head+i)%len(p.samples)] }
	p.asked, p.asked_reset, p.reset = out.escapes,p.reset,false
	return true
}

point_grant_current :: proc "contextless" (p: ^Point_Stream, at: int, s: ^Input_Service, slot: int) -> bool {
	if s.generation != p.generations[slot] { return false }
	return s.reader == nil || s.reader.epoch != max(u64) && s.reader.epoch == p.epochs[at][slot]
}

// Paired-kit hit data must refer to the same live window and inverse
// transform. A frame hit has no client layout. A content hit uses the
// session size serial in the floating profile.
point_layout :: proc "contextless" (reply: ^Point_Answer, slot: int) -> u64 {
	return reply.mappings[slot] if reply.sizes[slot] != {} else u64(reply.windows[slot])
}

point_size :: proc "contextless" (reply: ^Point_Answer, slot: int) -> protocol.Extent {
	return reply.sizes[slot] if reply.sizes[slot] != {} else protocol.GRID_DEFAULT
}

current_hit :: proc "contextless" (result: Point_Result, reply: ^Point_Answer, slot: int) -> bool {
	hit := result.hit
	size := point_size(reply,slot)
	if !protocol.grid_fits(size) || hit.window != reply.windows[slot] ||
	   hit.mapping != (0 if hit.frame else point_layout(reply,slot)) { return false }
	frame := hit.local[1] < 64 || reply.sizes[slot] != {} && edge_cursor(hit.local,size) != protocol.CURSOR_ARROW
	local := local_pixel(result.pixel,reply.origins[slot])
	return local[0] == i64(hit.local[0]) && local[1] == i64(hit.local[1]) &&
	       hit.local[0] < size[0] && hit.local[1] < size[1] && hit.frame == frame
}

finish_points :: proc "contextless" (p: ^Point_Stream, g: ^Input_Group, reply: ^Point_Answer, now: int,
                                     receipt: ^Point_Receipt = nil) -> bool {
	if g.scene <= 0 || g.desktop <= 0 || p.deadline == 0 || now >= p.deadline ||
	   reply.version != POINT_VERSION || reply.ticket != p.ticket || reply.revision == 0 ||
	   reply.count != u32(p.issued) || reply.shown != {} { return false }
	for result in reply.results[:p.issued] {
		if int(result.slot) > len(g.targets) || (result.slot == 0) != (result.hit.window == 0) { return false }
	}
	if receipt != nil { receipt^ = {ticket=p.ticket} }
	s := &g.targets[g.selected]
	for result, i in reply.results[:p.issued] {
		at := (p.head+i)%len(p.samples)
		// For a press, frame_down now tells whether the frame accepted it.
		defer resolve_reader_point(s,u8(at+1),p.frame_down)
		sample := p.samples[at]
		e := sample.change
		if e.kind == 1 {
			button := e.code-protocol.POINTER_LEFT
			if p.buttons[button] == (e.value == 1) { continue }
			p.buttons[button] = e.value == 1
			if button != 0 { continue }
			p.frame_down = false
			if e.value == 1 && task_closing(s,result.hit.window) {
				if s.reader != nil && s.reader.wait.guarded != 0 { lose_reader_keys(s) }
				continue
			}
			if e.value == 1 && press_control(s,p,g.selected,at,result,reply) { continue }
			// The scene owns the front frame. A new reader in its terminal, or
			// an Escape after this press, does not make the press invalid.
			if e.value == 1 && s.focused && !s.lost && s.action == .None && s.cycle.pending == 0 &&
			   int(result.slot) == g.selected+1 && result.hit.frame && current_hit(result,reply,g.selected) {
				p.frame_down = true
				if receipt != nil { receipt.frames |= u32(1)<<uint(i) }
			}
		}
		// A wheel outside capture belongs to its own target. A warning or
		// foreground refresh on another terminal cannot revoke that grant.
		wheel := e.kind == 2 && e.code == protocol.POINTER_WHEEL && p.buttons == {} &&
		         (s.reader == nil || !s.reader.box.held)
		if !wheel && !point_grant_current(p,at,s,g.selected) { continue }
		// The controller returns the original window's transform as well as
		// the top hit. No other window can inherit a held press.
		if s.reader != nil && s.reader.box.held {
			r := s.reader
			if !s.active || r.origin != reply.origins[g.selected] ||
			   r.box.mapping != point_layout(reply,g.selected) {
				cancel_reader_pointer(s)
				continue
			}
			if e.kind == 2 && e.code >= 2 { continue }
			local := local_pixel(result.pixel,r.origin)
			kind := Event_Kind.Absolute
			if e.kind == 1 { kind = .Button_Up }
			combine := kind == .Absolute && result.slot == u32(g.selected+1) &&
			           track_item(local,reply.sizes[g.selected]) == track_item(r.box.previous,reply.sizes[g.selected])
			route_pointer(s,{kind=kind,code=protocol.POINTER_LEFT,point=local,
			                 mapping=r.box.mapping,time_ns=sample.time_ns,combine=combine})
			continue
		}
		// Between clicks, remember even a brief departure. Revoking the
		// route here would also discard a completed but unread first click.
		if r := s.reader; r != nil && r.box.have_point && e.kind != 1 && e.code < 2 {
			if result.slot != u32(g.selected+1) || r.origin != reply.origins[g.selected] ||
			   r.box.mapping != point_layout(reply,g.selected) || !current_hit(result,reply,g.selected) ||
			   track_item(local_pixel(result.pixel,r.origin),reply.sizes[g.selected]) != track_item(r.box.previous,reply.sizes[g.selected]) {
				r.left_control = true
			}
		}
		guarded := e.kind == 1 && e.value == 1 && s.reader != nil && s.reader.wait.guarded != 0
		if result.slot == 0 {
			// An empty hit after retirement cannot distinguish a desktop
			// click from a vanished target. A stable miss is harmless.
			if guarded {
				for &other, slot in g.targets {
					if !point_grant_current(p,at,&other,slot) { lose_reader_keys(s); break }
				}
			}
			continue
		}
		slot := int(result.slot)-1
		target := &g.targets[slot]
		if s.cycle.pending != 0 || s.action != .None && !(wheel && slot != g.selected && s.action == .Input_Lost) {
			continue
		}
		if task_closing(s,result.hit.window) || !point_grant_current(p,at,target,slot) || target.fresh & (1<<uint(slot)) != 0 ||
		   target.reader != nil && !current_hit(result,reply,slot) {
			// Refused stale ownership is not evidence that intervening
			// typing was intended for the still-visible old foreground.
			if guarded { lose_reader_keys(s) }
			continue
		}
		if e.kind == 1 && e.value == 1 && result.hit.frame && !s.lost {
			p.frame_down = true
			if receipt != nil { receipt.frames |= u32(1)<<uint(i) }
		}
		if target.reader != nil {
			route := Pointer_Route{reply.windows[slot],target.generation}
			size := point_size(reply,slot)
			if p.scroll[at] & (1<<uint(slot)) != 0 && target.reader.scroll &&
			   scroll_allowed(result.hit,route,{0,64,size[0],size[1]-64}) {
				if wheel {
					reader_wheel(target,result.hit.mapping,sample.time_ns,i32(e.value))
				}
				if e.kind == 1 && e.value == 1 && slot == g.selected && s.active && s.focused {
					local := local_pixel(result.pixel,reply.origins[slot])
					if track_item(local,size) != 0 {
						target.reader.origin = reply.origins[slot]
						route_pointer(target,{kind=.Button_Down,code=e.code,point=local,
						                      mapping=result.hit.mapping,time_ns=sample.time_ns})
					}
				}
			}
		}
		if e.kind == 1 && e.code == protocol.POINTER_LEFT && e.value == 1 &&
		   (!s.focused || slot != g.selected) && !s.lost {
			// The selecting press and its release never become client events.
			// Revoke typing before asking the desktop for the trusted cue.
			choose_window(s,p,result.hit.window)
		}
	}
	p.head, p.count = (p.head+p.issued)%len(p.samples), p.count-p.issued
	p.deadline, p.issued = 0, 0
	p.asked, p.asked_reset = 0,false
	return true
}

// Only the controller projects the fractional position. Use the same
// projected pixel for drawing and for every decision in this report.
Scene_Point :: struct {
	// A retained window can move without changing its reader or identity.
	// Only reports received after its current placement was confirmed
	// can initiate actions there. Ordinary repaint leaves this unchanged.
	confirmed_at: [protocol.GRID_WINDOWS]u64,
	// Where each window was shown until then. An earlier press there was
	// meant for it, even if a different window is exposed there now.
	vacated: [protocol.GRID_WINDOWS]protocol.Rect,
	logical: render.Cursor_Point,
	axes: [2]i64,
	known: [2]bool,
	last, pending, flight, shown: protocol.Cursor_Update,
}

// Hover follows confirmed placement, independently of keyboard focus.
hover_point :: proc "contextless" (c: ^Scene_Point, pixel: Point, hit: Pointer_Hit, size: protocol.Extent = {}) {
	next := protocol.Cursor_Update{protocol.CURSOR_ARROW,pixel}
	if hit.window != 0 && hit.frame && size != {} { next.shape = edge_cursor(hit.local,size) }
	if hit.window != 0 && !hit.frame && hit.mapping != 0 {
		r := term.cell_area(size if size != {} else protocol.GRID_DEFAULT)
		x,y := hit.local[0],hit.local[1]
		if x >= r.x && x < r.x+r.width && y >= r.y && y < r.y+r.height { next.shape = protocol.CURSOR_TEXT }
	}
	if next != c.last { c.last, c.pending = next, next }
}

move_point :: proc "contextless" (c: ^Scene_Point, mapping: render.Cursor_Map, mode: u32, e: protocol.Pointer_Change,
                                  scene: ^Pointer_Scene = nil) -> (Pointer_Hit, bool) {
	absolute := mode != 0
	if !protocol.valid_change(absolute,e) { return {},false }
	pixel := c.last.pixel
	if (e.kind == 2 || e.kind == 3) && e.code < 2 {
		axis := e.code
		if absolute {
			c.axes[axis], c.known[axis] = i64(e.value),true
			if !c.known[0] || !c.known[1] { return {},true }
			if mode == POINT_CONSOLE {
				// Display1 scales native pixel indices using the dimension.
				// Undo that transform once, before drawing and targeting.
				if mapping.percent != 100 { return {},false }
				for value,i in c.axes {
					size := mapping.last[i]/render.CURSOR_UNIT + 1
					if size > 32767 { return {},false }
					pixel := min((value*size+16383)/32767,size-1)
					c.logical[i] = pixel*render.CURSOR_UNIT
				}
			} else {
				point, ok := render.absolute_point(mapping,c.axes,32767)
				if !ok { return {},false }
				c.logical = point
			}
		} else {
			if !c.known[0] {
				c.logical = {mapping.last[0]/2,mapping.last[1]/2}
				c.known = {true,true}
			}
			c.logical[axis] += i64(i32(e.value))*render.CURSOR_UNIT
		}
		ok: bool
		pixel, ok = render.cursor_pixel(mapping,&c.logical)
		if !ok { return {},false }
	} else if c.last.shape <= protocol.CURSOR_HIDE {
		return {},true
	}
	hit := pointer_hit(scene,nil,pixel)
	scene_hover(c,scene,pixel,hit)
	return hit,true
}

resolve_points :: proc "contextless" (c: ^Scene_Point, extent: protocol.Extent, scene: ^Pointer_Scene, revision: u64,
                                     q: ^Point_Question, answer: ^Point_Answer, menu: Window_Menu = {}) -> bool {
	if q.version != POINT_VERSION || q.ticket == 0 || q.count > POINT_TURN || q.absolute > POINT_CONSOLE ||
	   q.reset > 1 || q.reset == 0 && q.count == 0 && q.escapes == 0 ||
	   q.escapes >> (q.count+1) != 0 || revision == 0 { return false }
	mapping, ok := render.cursor_map(extent,100)
	if !ok { return false }
	next := c^
	if q.reset != 0 {
		next = {confirmed_at=c.confirmed_at,vacated=c.vacated,flight=c.flight,shown=c.shown}
		if c.last.shape > protocol.CURSOR_HIDE || c.shown.shape > protocol.CURSOR_HIDE || c.flight.shape > protocol.CURSOR_HIDE {
			next.last, next.pending = {shape=protocol.CURSOR_HIDE}, {shape=protocol.CURSOR_HIDE}
		}
	}
	answer^ = {version=POINT_VERSION,count=q.count,ticket=q.ticket,revision=revision}
	for id, slot in scene.windows.ids {
		if id == 0 { continue }
		origin, layout := held_origin(scene,id)
		if layout != 0 {
			answer.origins[slot], answer.windows[slot] = origin,id
			if scene.floating {
				a := scene.surfaces[slot].area
				answer.sizes[slot],answer.mappings[slot] = {a.width,a.height},layout
			}
		}
	}
	for sample, i in q.samples[:q.count] {
		hit, valid := move_point(&next,mapping,q.absolute,sample.change,scene)
		if sample.time_ns == 0 || !valid { return false }
		if next.last.shape <= protocol.CURSOR_HIDE { continue }
		r := &answer.results[i]
		r.pixel = next.last.pixel
		// A press at a point not yet visible is ambiguous. Motion can
		// still update the display while a previous switch is delayed.
		action := sample.change.kind == 1 && sample.change.value == 1 ||
		          sample.change.kind == 2 && sample.change.code == protocol.POINTER_WHEEL
		if action && (next.last != next.shown || next.flight != {} && next.flight != next.last) { continue }
		if action && scene.floating {
			blocked := scene.reordering && len(scene.surfaces) == 2 &&
			           point_in(r.pixel,scene.surfaces[0].area) && point_in(r.pixel,scene.surfaces[1].area)
			for a in scene.disputed { if point_in(r.pixel,a) { blocked = true; break } }
			for a, slot in next.vacated {
				if sample.time_ns <= next.confirmed_at[slot] && point_in(r.pixel,a) { blocked = true }
			}
			if blocked { continue }
		}
		r.hit = hit
		if r.hit.window != 0 {
			for id, slot in scene.windows.ids {
				if id != r.hit.window { continue }
				// At equal clock readings the order is unknown. Keep
				// cursor motion and releases, but refuse this hit.
				if action && sample.time_ns <= next.confirmed_at[slot] { r.hit = {} }
				else { r.slot = u32(slot+1) }
				break
			}
		}
		if sample.change.kind == 1 && sample.change.code == protocol.POINTER_LEFT && sample.change.value == 1 {
			r.command = window_hit(menu,extent,answer,r^,sample.time_ns)
		}
	}
	c^ = next
	return true
}
