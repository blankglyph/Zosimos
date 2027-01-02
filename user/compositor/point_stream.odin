package compositor

import "os:abi"
import "os:protocol"
import "os:render"
import term "os:terminal"

// Private to the service and the live scene. One outstanding collection.
// Each reply refers to the same ordered prefix, never to a later position.
POINT_VERSION :: 13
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
#assert(POINT_TURN <= 8)
// The scene mirrors this visual state. Only the input owner can commit
// a release, and only against the same lifetime and placement.
Title_Button :: struct {
	window: Window_Id,
	command: Window_Command,
}
Title_Hold :: struct {
	button: Title_Button,
	area: protocol.Rect,
	selected: int,
	generation, owner_generation: u64,
}

Point_Receipt :: struct {
	ticket: u64,
	frames: u32, // Only individually accepted primary frame presses.
	clicks: u32,
	generation: u64, // Only for admitted client input.
	pressed: Title_Button,
	maximize: Window_Id, // A matched release, never a raw press.
	cancelled: bool, // The client ran out of ordered input space.
	panel: u8, // Press and release need the panel's own focus interval.
	changes: u32, // Detailed client samples. Only the scene can start capture.
	modifiers: [POINT_TURN]u8,
}
Point_Result :: struct {
	pixel: Point,
	hit: Pointer_Hit,
	slot: u32, // one based
	command: Window_Command,
}
Point_Reply :: struct($N: int) {
	version, count: u32,
	ticket, revision: u64,
	shown: Pointer_Cue,
	origins: [N]Point,
	windows: [N]Window_Id,
	results: [POINT_TURN]Point_Result,
	sizes: [N]protocol.Extent,
	mappings: [N]u64,
}
Point_Answer :: Point_Reply(FLOATING_LIMIT)
#assert(size_of(Point_Reply(FLOATING_LIMIT)) == 424 && size_of(Point_Reply(FLOATING_LIMIT)) <= len(abi.Payload))
#assert(size_of(Point_Question) == 144 && size_of(Point_Answer) == 424)
#assert(size_of(Point_Question) <= size_of(abi.Payload))
#assert(size_of(Point_Answer) <= size_of(abi.Payload))

// Input owner. Retain reports while a slow controller is considering a
// previous question. No application can supply a target or a coordinate.
Point_Stream :: struct {
	recovery: Point_Recovery,
	samples: [64]Point_Sample,
	epochs: [64][FLOATING_LIMIT]u64,
	scroll: [64]u8, // Per-report opt-in mask at receipt.
	buttons: [3]bool,
	primary: bool, // At the tail, including unresolved reports.
	head, count, issued: int,
	ticket: u64,
	deadline: int,
	absolute, announced, reset, window: bool,
	capture: enum u8 { Free, Armed, Active },
	selection: Window_Id,
	generations: [FLOATING_LIMIT]u64,
	frame_down: bool, // At the last accepted prefix.
	escape_before: [64]bool,
	escape_tail: bool,
	asked: u32, // Escapes in the outstanding question.
	asked_reset: bool, // It is also the first to report a loss.
	title: Title_Hold,
	title_after: int, // Earliest normal collection of this button's release.
	key_cut: [64]u64, // Last application key received before each sample.
	modifiers: [64]u8,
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
	p.reset, p.selection, p.title, p.title_after = true, 0, {}, 0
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
		p.epochs[at][CLIENT_INDEX],p.key_cut[at],p.modifiers[at] = 0,0,0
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
			if g.selected == CLIENT_INDEX && s.detailed && current_client_input(s,s.generation) {
				p.epochs[at][CLIENT_INDEX] = s.generation
				p.key_cut[at],p.modifiers[at] = s.taken+u64(s.count),key_modifiers(&s.keys)
			}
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

// Let the compositor present a tap before its release can remove the
// window. Only a matching primary up waits. Keep the original input
// expiry and reserve time for the scene to recheck the visible target.
TITLE_FEEDBACK_NS :: 70_000_000
title_wake :: proc "contextless" (p: ^Point_Stream) -> int {
	if p.title == {} || p.reset || p.count == 0 || p.deadline != 0 || p.escape_before[p.head] { return 0 }
	e := p.samples[p.head].change
	if e.kind != 1 || e.code != protocol.POINTER_LEFT || e.value != 0 { return 0 }
	return min(p.title_after,point_due(p)-20_000_000)
}

// Split at keys, even when several reports fit in one question. The
// device owner orders admission. The scene never guesses from timestamps.
keys_before_point :: proc "contextless" (p: ^Point_Stream, s: ^Input_Service) -> int {
	if !s.detailed || p.count == 0 || p.epochs[p.head][CLIENT_INDEX] != s.generation { return s.count }
	return clamp(int(p.key_cut[p.head])-int(s.taken),0,s.count)
}

// A pending press might have selected a peer. If its answer is lost,
// typing received behind it cannot safely go to either application.
interrupt_client_keys :: proc "contextless" (p: ^Point_Stream, s: ^Input_Service) {
	if !s.detailed || !s.active || s.count == 0 { return }
	for i in 0..<p.count {
		at := (p.head+i)%len(p.samples)
		change := p.samples[at].change
		if change.kind == 1 && change.code == protocol.POINTER_LEFT && change.value == 1 &&
		   p.epochs[at][CLIENT_INDEX] == s.generation && p.key_cut[at] < s.taken+u64(s.count) {
			lose_reader_keys(s)
			return
		}
	}
}

point_ready :: proc "contextless" (p: ^Point_Stream, now := max(int)) -> bool {
	return p.issued == 0 && p.deadline == 0 && (p.reset || p.count > 0 || p.escape_tail) && now >= title_wake(p)
}

// Start the bound at receipt, including time waiting to be collected.
// A reset-only question has no sample, so retain its own response bound.
point_due :: proc "contextless" (p: ^Point_Stream) -> int {
	if p.count == 0 { return p.deadline }
	due := min(int(p.samples[p.head].time_ns),max(int)-POINT_LIMIT_NS)+POINT_LIMIT_NS
	return due if p.deadline == 0 else min(due,p.deadline)
}

ask_scene :: proc "contextless" (p: ^Point_Stream, g: ^Input_Group, now: int, out: ^Point_Question) -> bool {
	if g.desktop <= 0 || g.scene <= 0 || !point_ready(p,now) || p.ticket == max(u64) { return false }
	due := point_due(p)
	if due != 0 && now >= due { return false }
	p.ticket += 1
	// A shorter turn must not change the packet layout.
	turn :: #config(INPUT_SCENE_LIMIT, POINT_TURN)
	#assert(turn >= 1 && turn <= POINT_TURN)
	p.issued = min(turn,p.count)
	s := &g.targets[g.selected]
	if g.selected == CLIENT_INDEX && s.detailed && s.active {
		for i in 0..<p.issued {
			at := (p.head+i)%len(p.samples)
			if p.epochs[at][CLIENT_INDEX] == s.generation && p.key_cut[at] > s.taken {
				// A full client must never pin desktop hit testing or
				// title releases behind its queued suffix. Refuse any
				// out-of-order content samples in finish_points.
				if i == 0 && s.staged == len(s.bytes) { break }
				if i == 0 && !p.reset { p.issued = 0; return false }
				p.issued = i
				break
			}
		}
	}
	// A down and up from the same report must be separate turns when
	// a title button is possible. Resolve motion before the up too, so
	// leaving the control cancels it without waiting for the timer.
	if g.targets[g.selected].tasks.ids != {} {
		down := p.title != {}
		for i in 0..<p.issued {
			e := p.samples[(p.head+i)%len(p.samples)].change
			if e.kind != 1 || e.code != protocol.POINTER_LEFT { continue }
			if down && e.value == 0 && i > 0 { p.issued = i; break }
			down = e.value == 1
		}
	}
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
point_layout :: proc "contextless" (reply: ^Point_Reply($N), slot: int) -> u64 {
	return reply.mappings[slot] if reply.sizes[slot] != {} else u64(reply.windows[slot])
}

point_size :: proc "contextless" (reply: ^Point_Reply($N), slot: int) -> protocol.Extent {
	return reply.sizes[slot] if reply.sizes[slot] != {} else protocol.GRID_DEFAULT
}

// Check the size against the receiver's own owner record, then apply
// the same trusted frame boundaries as the scene.
current_hit :: proc "contextless" (result: Point_Result, reply: ^Point_Reply($N), slot: int,
                                   owner := Window_Owner.Terminal) -> bool {
	hit := result.hit
	size := point_size(reply,slot)
	if !frame_fits(owner,size) || hit.window != reply.windows[slot] ||
	   hit.mapping != (0 if hit.frame else point_layout(reply,slot)) { return false }
	frame := hit.local[1] < FRAME_HEADER || reply.sizes[slot] != {} && edge_cursor(hit.local,size) != protocol.CURSOR_ARROW
	local := local_pixel(result.pixel,reply.origins[slot])
	return local[0] == i64(hit.local[0]) && local[1] == i64(hit.local[1]) &&
	       hit.local[0] < size[0] && hit.local[1] < size[1] && hit.frame == frame
}

// Match one result to the receiver's own window record. The caller routes
// by the owner and endpoint returned here. A slot number never indexes a
// terminal table, and a valid hit by itself authorizes no delivery.
bound_hit :: proc "contextless" (set: ^Window_Set, result: Point_Result, reply: ^Point_Reply($N)) -> (Window_Binding,bool) {
	slot := int(result.slot)-1
	if slot < 0 || slot >= N || slot >= len(set.records) { return {},false }
	key := set.records[slot]
	// Both owners can now have identical bounds and title hits. Check the
	// binding against the paired input route independently of geometry.
	if (slot == CLIENT_INDEX) != (key.owner == .Application) { return {},false }
	if key.id == 0 || key.id != result.hit.window || !current_hit(result,reply,slot,key.owner) { return {},false }
	return key,true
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
		if p.asked & (u32(1)<<uint(i)) != 0 { p.title = {} }
		// For a press, frame_down now tells whether the frame accepted it.
		defer resolve_reader_point(s,u8(at+1),p.frame_down)
		sample := p.samples[at]
		e := sample.change
		if p.title != {} && e.kind != 1 && e.code < 2 && !over_title(p.title,result,reply) {
			p.title = {}
		}
		if e.kind == 1 {
			button := e.code-protocol.POINTER_LEFT
			if p.buttons[button] == (e.value == 1) { continue }
			p.buttons[button] = e.value == 1
			if button != 0 { continue }
			p.frame_down = false
			if result.command == .Block && result.slot == 0 && receipt != nil && g.selected == CLIENT_INDEX &&
			   s.active && !s.detailed && !s.lost && s.action == .None && s.cycle.pending == 0 &&
			   point_grant_current(p,at,s,g.selected) {
				receipt.panel |= u8(1)<<uint(i)
			}
			if e.value == 0 && p.title != {} {
				held := p.title
				p.title = {}
				if held == title_candidate(s,p,g.selected,at,result,reply,g.targets) {
					slot := int(result.slot)-1
					if s.adjust.mode == .Menu { window_command(s,.Cancel) }
					if held.button.command == .Maximize {
						if receipt != nil {
							receipt.maximize = held.button.window
							if !s.focused || slot != g.selected { choose_window(s,p,held.button.window) }
						}
					} else { title_action(s,slot,held.button.command) }
				}
				continue
			}
			if e.value == 1 && task_closing(s,result.hit.window) {
				if s.reader != nil && s.reader.wait.guarded != 0 { lose_reader_keys(s) }
				continue
			}
			if e.value == 1 && press_control(s,p,g.selected,at,result,reply,g.targets) {
				if p.title != {} { p.title_after = min(now,max(int)-TITLE_FEEDBACK_NS)+TITLE_FEEDBACK_NS }
				continue
			}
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
		// Captured motion and release may be over another window. Only
		// acknowledge the original, still active application interval.
		detail := receipt != nil && g.selected == CLIENT_INDEX && s.detailed &&
		          current_client_input(s,p.epochs[at][CLIENT_INDEX]) && s.action == .None &&
		          s.cycle.pending == 0 && point_grant_current(p,at,s,CLIENT_INDEX)
		if detail && p.key_cut[at] != s.taken {
			if int(result.slot) == CLIENT_INDEX+1 && !result.hit.frame && (wheel || e.kind == 1 && e.value == 1) {
				receipt.cancelled = true
			}
			detail = false
		}
		if detail && (e.kind == 1 && e.value == 0 || e.kind != 1 && e.code < 2 && p.buttons[0]) {
			receipt.generation,receipt.modifiers[i] = s.generation,p.modifiers[at]
			receipt.changes |= u32(1)<<uint(i)
		}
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
		   (target.reader != nil || slot == CLIENT_INDEX) && !current_hit(result,reply,slot,.Application if slot == CLIENT_INDEX else .Terminal) {
			// Refused stale ownership is not evidence that intervening
			// typing was intended for the still-visible old foreground.
			if guarded { lose_reader_keys(s) }
			continue
		}
		if e.kind == 1 && e.value == 1 && result.hit.frame && !s.lost {
			p.frame_down = true
			if receipt != nil { receipt.frames |= u32(1)<<uint(i) }
		}
		if slot == CLIENT_INDEX && detail && !result.hit.frame && (wheel || e.kind == 1 && e.value == 1) {
			receipt.generation,receipt.modifiers[i] = s.generation,p.modifiers[at]
			receipt.changes |= u32(1)<<uint(i)
		}
		if slot == CLIENT_INDEX && slot == g.selected && !s.detailed && s.active && s.focused && !s.lost &&
		   e.kind == 1 && e.code == protocol.POINTER_LEFT && e.value == 1 && !result.hit.frame && receipt != nil {
			// A second click or a click after a full packet and queued
			// suffix cannot be represented by the one ordered click slot.
			if s.staged_click || s.staged == len(s.bytes) && s.count != 0 {
				lose_reader_keys(s)
				receipt.clicks = 0
			} else {
				s.staged_click = true
				receipt.generation = s.generation
				receipt.clicks |= u32(1)<<uint(i)
			}
		}
		if target.reader != nil {
			route := Pointer_Route{reply.windows[slot],target.generation}
			size := point_size(reply,slot)
			if p.scroll[at] & (1<<uint(slot)) != 0 && target.reader.scroll &&
			   scroll_allowed(result.hit,route,{0,FRAME_HEADER,size[0],size[1]-FRAME_HEADER}) {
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
	if p.asked & (u32(1)<<uint(p.issued)) != 0 { p.title = {} }
	if p.title == {} { p.title_after = 0 }
	if receipt != nil { receipt.pressed = p.title.button }
	p.head, p.count = (p.head+p.issued)%len(p.samples), p.count-p.issued
	p.deadline, p.issued = 0, 0
	p.asked, p.asked_reset = 0,false
	return true
}

// Only the controller projects the fractional position. Use the same
// projected pixel for drawing and for every decision in this report.
Scene_Cursor :: struct($N: int) {
	// A retained window can move without changing its reader or identity.
	// Only reports received after its current placement was confirmed
	// can initiate actions there. Ordinary repaint leaves this unchanged.
	confirmed_at: [N]u64,
	// Where each window was shown until then. An earlier press there was
	// meant for it, even if a different window is exposed there now.
	vacated: [N]protocol.Rect,
	earlier: [N]Past_Place, // Kept by retire_place across quick switches.
	logical: render.Cursor_Point,
	axes: [2]i64,
	known: [2]bool,
	last, pending, flight, shown: protocol.Cursor_Update,
}
Scene_Point :: Scene_Cursor(FLOATING_LIMIT)
Past_Place :: struct { area: protocol.Rect, until: u64 }

// Call once a switch has replaced the picture at `before`. A report can
// wait for POINT_LIMIT_NS, long enough for a second switch to overtake it.
// Keep the previous place with its own cutoff, so a press aimed there is
// refused and one that already saw the change is not. If a third switch
// lands as soon, combine the two oldest places and refuse a little more.
retire_place :: proc "contextless" (c: ^Scene_Cursor($N), slot: int, before: protocol.Rect, now: u64) {
	recent :: proc "contextless" (at, now: u64) -> bool { return now-at < POINT_LIMIT_NS }
	last := Past_Place{c.vacated[slot],min(c.confirmed_at[slot],now)}
	old := &c.earlier[slot]
	if last.area != {} && recent(last.until,now) {
		if old.area != {} && recent(old.until,now) {
			a,b := old.area,last.area
			x,y := min(a.x,b.x),min(a.y,b.y)
			last.area = {x,y,max(a.x+a.width,b.x+b.width)-x,max(a.y+a.height,b.y+b.height)-y}
		}
		old^ = last
	}
	c.vacated[slot],c.confirmed_at[slot] = before,now
}

// Several raises can share one switch. Every window that moved ahead of
// another needs fresh input, not only the one now in front. A raise leaves
// no place behind, so windows it did not pass keep their earlier presses.
retire_order :: proc "contextless" (c: ^Scene_Cursor($N), old, new: Window_Order, now: u64) {
	for slot in 0..<N {
		for other in 0..<N {
			if order_rank(old,other) < order_rank(old,slot) && order_rank(new,slot) < order_rank(new,other) {
				retire_place(c,slot,{},now)
				break
			}
		}
	}
}

// Hover follows confirmed placement, independently of keyboard focus.
// Only a terminal's cells take the text cursor. Other content has no say.
hover_point :: proc "contextless" (c: ^Scene_Cursor($N), pixel: Point, hit: Pointer_Hit, size: protocol.Extent = {},
                                   owner := Window_Owner.None) {
	next := protocol.Cursor_Update{protocol.CURSOR_ARROW,pixel}
	if hit.window != 0 && hit.frame && size != {} { next.shape = edge_cursor(hit.local,size) }
	if hit.window != 0 && owner != .Application && !hit.frame && hit.mapping != 0 {
		r := term.cell_area(size if size != {} else protocol.GRID_DEFAULT)
		x,y := hit.local[0],hit.local[1]
		if x >= r.x && x < r.x+r.width && y >= r.y && y < r.y+r.height { next.shape = protocol.CURSOR_TEXT }
	}
	if next != c.last { c.last, c.pending = next, next }
}

move_point :: proc "contextless" (c: ^Scene_Cursor($N), mapping: render.Cursor_Map, mode: u32, e: protocol.Pointer_Change,
                                  scene: ^Hit_Scene(N) = nil) -> (Pointer_Hit, bool) {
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
	hit := grid_hit(scene,pixel)
	scene_hover(c,scene,pixel,hit)
	return hit,true
}

resolve_points :: proc "contextless" (c: ^Scene_Cursor($N), extent: protocol.Extent, scene: ^Hit_Scene(N), revision: u64,
                                     q: ^Point_Question, answer: ^Point_Reply(N), menu: Window_Menu = {}) -> bool {
	if q.version != POINT_VERSION || q.ticket == 0 || q.count > POINT_TURN || q.absolute > POINT_CONSOLE ||
	   q.reset > 1 || q.reset == 0 && q.count == 0 && q.escapes == 0 ||
	   q.escapes >> (q.count+1) != 0 || revision == 0 { return false }
	mapping, ok := render.cursor_map(extent,100)
	if !ok { return false }
	next := c^
	if q.reset != 0 {
		next = {confirmed_at=c.confirmed_at,vacated=c.vacated,earlier=c.earlier,flight=c.flight,shown=c.shown}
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
		// A frame release can now commit a title action. Check both ends
		// against the same visible stack, pending changes and vacated areas.
		// Even if a hit is refused, a drag still gets the release pixel.
		primary := sample.change.kind == 1 && sample.change.code == protocol.POINTER_LEFT
		frame_up := primary && sample.change.value == 0 && scene.floating && hit.frame
		action := frame_up || sample.change.kind == 1 && sample.change.value == 1 ||
		          sample.change.kind == 2 && sample.change.code == protocol.POINTER_WHEEL
		if scene.floating && point_in(r.pixel,menu.panel) {
			if primary && next.last == next.shown && (next.flight == {} || next.flight == next.last) &&
			   sample.time_ns > menu.tasks_at { r.command = .Block }
			continue
		}
		if action && (next.last != next.shown || next.flight != {} && next.flight != next.last) { continue }
		// A start-menu press belongs to the desktop, even over an exposed
		// window. Dismissing it must not activate the underlying control.
		if action && scene.floating {
			if cmd := start_hit(menu,extent,r.pixel,sample.time_ns); cmd != .None {
				if primary && !frame_up { r.command = cmd }
				continue
			}
			blocked := reorder_doubt(scene,r.pixel)
			for a, i in scene.disputed {
				if point_in(r.pixel,a) && !hidden_behind(scene,hit.window,i/4) { blocked = true; break }
			}
			for a, slot in next.vacated {
				if hidden_behind(scene,hit.window,slot) { continue }
				if sample.time_ns <= next.confirmed_at[slot] && point_in(r.pixel,a) { blocked = true }
				old := next.earlier[slot]
				if sample.time_ns <= old.until && point_in(r.pixel,old.area) { blocked = true }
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
		if primary && (sample.change.value == 1 || frame_up) {
			if frame_up && (r.slot == 0 || menu.start_pending ||
			   title_hit(int(r.slot)-1,answer.sizes[r.slot-1],r.hit.local) == .None) { continue }
			owner := scene.owners[r.slot-1] if r.slot != 0 else Window_Owner.None
			r.command = window_hit(menu,extent,answer,r^,sample.time_ns,owner)
		}
	}
	c^ = next
	return true
}
