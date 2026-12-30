#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

when abi.OFFLINE_KIT {
	role_state: struct { readers: [WINDOWS]Reader }
	reader_order: Event_Order
	// A port is watched for new work only while no read is pending.
	// Waiting for a person has no timeout. Once submitted the exact request
	// is watched instead and a reply always wins a race with cancellation.
	Device_Input :: struct {
		endpoint, request, due: int,
		snapshot, claiming, checking_room: bool,
		barrier: protocol.Point_Barrier,
	}

	device_watch :: proc "contextless" (d: Device_Input) -> int {
		return d.request if d.request > 0 else d.endpoint
	}

	forget_read :: proc "contextless" (d: ^Device_Input) {
		if d.request > 0 { rt.close(d.request) }
		d.request, d.due, d.snapshot, d.checking_room = 0, 0, false, false
	}

	revoke_points :: proc "contextless" (g: ^Input_Group, host := false) {
		if g.selected == CLIENT_INDEX { interrupt_client_keys(&points,&g.targets[g.selected]) }
		for &s in g.targets {
			// An ordinary failure cannot restore the retired key interval.
			// A host boundary below can establish a fresh one.
			if !host && s.action == .Point_Window { lose_reader_keys(&s); continue }
			cancel_reader_pointer(&s)
			cancel_point_selection(&s)
		}
		if points.recovery.cue.state == .Resume || points.recovery.cue.state == .Spare {
			notice(&points,points.recovery.cue.state)
			return
		}
		withdraw_points(&points)
	}

	// The host blocks new edges until it receives the exact acknowledgement.
	// Discard the old read before resetting its generation. Never wait on a
	// pointer or a scene here. The pointer flush runs in its usual read slot.
	host_boundary :: proc "contextless" (g: ^Input_Group, keys, pointer: ^Device_Input, reset, signal: int) {
		if signal < 0 || signal&3 == 0 { rt.exit(1) }
		s := &g.targets[g.selected]
		// Pointer exit alone leaves typing, modifiers and any keyboard
		// request intact. An untaken selection already retired its keys
		// and needs a new interval even if the same reader resumes.
		if signal&3 == protocol.HOST_LEAVE && s.action != .Point_Window {
			revoke_points(g,true)
			return
		}
		unconfirmed := signal&protocol.HOST_UNSENT != 0
		if s.reader != nil { unconfirmed = unconfirmed || unsettled_typing(s.reader) }
		else { unconfirmed = unconfirmed || s.count != 0 || s.staged != 0 || s.staged_click }
		map_at_loss := s.keys
		// Retire the entire suffix before pointer cancellation can make a
		// waiting history command eligible. Do not wait for a receipt.
		drop_text(s)
		// Blur supersedes a pending relative switch too. A pointer-only
		// departure above leaves the keyboard gesture alone.
		cancel_point_selection(s,true)
		revoke_points(g,true)
		points.recovery.down = false
		// A terminal with a copied packet must stop at its next status
		// check, even while we settle the outstanding device observation.
		s.changed = true
		publish_input(g)
		if keys.request > 0 {
			snapshot := keys.snapshot
			if _, rc := rt.wait_until([]int{keys.request},keys.due); rc != 0 { rt.exit(1) }
			result := collect_input(keys)
			if result.kind == .Unknown && result.value == abi.CANCELLED { rt.exit(protocol.KEY_OVERDUE) }
			if result.kind != .Replied && result.kind != .Rejected { rt.exit(1) }
			if result.kind == .Replied && result.value != abi.WOULD_BLOCK {
				unconfirmed = unconfirmed || result.value != 0 ||
				              interrupted_typing(&map_at_loss,s.generation,rt.message(),snapshot,s.detailed)
			}
		}
		next := reset_keys(reset,true)
		if next == abi.NO_SPACE && pointer.request > 0 {
			lose_points(g,pointer)
			next = reset_keys(reset,true)
		}
		if next <= 0 || u64(next) <= s.generation { rt.exit(1) }
		if rt.message().length > 0 && interrupted_typing(&map_at_loss,s.generation,rt.message(),true,s.detailed) {
			unconfirmed = true
		}
		if s.active && unconfirmed { lose_reader_keys(s) }
		s.generation, s.changed = u64(next),true
	}

	lose_points :: proc "contextless" (g: ^Input_Group, d: ^Device_Input) {
		forget_read(d)
		if d.endpoint > 0 { rt.close(d.endpoint) }
		d^ = {}
		revoke_points(g)
		notice(&points,.Unavailable)
	}

	submit_input :: proc "contextless" (d: ^Device_Input, op: u64, snapshot := false, barrier: protocol.Point_Barrier = {}, room := false) -> int {
		m := rt.message()
		m^ = {op=op}
		if room {
			m.length = u64(copy(m.bytes[:],transmute([]u8)string(protocol.INPUT_ROOM)))
		} else if u8(barrier) != 0 {
			m.bytes[0], m.bytes[1], m.length = protocol.POINT_BARRIER_VERSION,u8(barrier),2
		} else if snapshot {
			m.length = len(protocol.KEY_SNAPSHOT)
			copy(m.bytes[:], transmute([]u8)string(protocol.KEY_SNAPSHOT))
		}
		h := rt.submit(d.endpoint,abi.REPLY_VALUE)
		if h <= 0 { return h }
		d.request, d.due, d.snapshot = h, rt.monotonic_ns()+POINT_LIMIT_NS, snapshot
		d.checking_room = room
		d.barrier = barrier
		if barrier == .Resume { points.recovery.resuming = true }
		return 0
	}

	collect_input :: proc "contextless" (d: ^Device_Input) -> abi.Request_Result {
		reply, rc := rt.collect(d.request,rt.monotonic_ns() >= d.due)
		if rc != 0 { rt.close(d.request); reply = {.Unknown,rc} }
		d.request, d.due, d.snapshot, d.checking_room = 0, 0, false, false
		return reply
	}

	// Use only the selected device's ordinary request slot. Capacity is
	// advisory until a fresh answer. Never retire a device on a missed
	// probe or interpret an answer as an input report.
	Room_Check :: struct {
		signal, until, remaining: int,
	}

	check_room :: proc "contextless" (q: ^Room_Check, window: int, keys, pointer: ^Device_Input) {
		d,op := keys,u64(protocol.KEY_EVENT)
		if q.signal&protocol.HOST_POINT != 0 { d,op = pointer,protocol.POINTER_READ }
		status := protocol.HOST_BUSY
		if d.endpoint <= 0 || d.claiming {
			status = protocol.HOST_OFFLINE
		} else if d.checking_room {
			return
		} else if rt.monotonic_ns() < q.until {
			if d.request > 0 || q.remaining > 0 || submit_input(d,op,room=true) == 0 {
				if d.checking_room { d.due = min(d.due,q.until) }
				return
			}
		}
		require(rt.invoke(abi.SYS_OUT,window,0,q.signal|status) == 0)
		q^ = {}
	}

	finish_room :: proc "contextless" (q: ^Room_Check, window: int, d: ^Device_Input) {
		status := protocol.HOST_BUSY
		r := collect_input(d)
		point := q.signal&protocol.HOST_POINT != 0
		op := protocol.POINTER_READ if point else protocol.KEY_EVENT
		if r.kind == .Replied && rt.message().length == 0 && rt.message().op == u64(op) {
			if point && r.value > 0 && r.value <= protocol.WINDOW_POINTS {
				// Let ordinary reads make progress. Q35 moves return up to
				// three descriptors per packet. Always sample again before
				// granting, even if the estimate or device changed.
				q.remaining = (r.value+2)/3
				return
			}
			if r.value == 0 { status = 0 }
		}
		require(rt.invoke(abi.SYS_OUT,window,0,q.signal|status) == 0)
		q^ = {}
	}

	start_points :: proc "contextless" (g: ^Input_Group, d: ^Device_Input) {
		notice(&points,.Checking)
		if d.endpoint <= 0 || submit_input(d,protocol.POINTER_READ,barrier=.Start) != 0 { lose_points(g,d) }
	}

	claim_point :: proc "contextless" (g: ^Input_Group, d: ^Device_Input, spare: int) {
		// A choice may have been withdrawn during confirmation. Init
		// rechecks the exact live match at commitment too.
		events, rc := rt.wait_events([]int{spare},0)
		d^ = {endpoint=spare,claiming=true}
		if rc != 0 || !rt.is_ready(&events,spare) || rt.is_closed(&events,spare) {
			lose_points(g,d)
			return
		}
		notice(&points,.Checking)
		rt.message()^ = {op=protocol.POINT_SPARE}
		d.request = rt.submit(spare,abi.REPLY_HANDLE)
		if d.request <= 0 { lose_points(g,d); return }
		d.due = rt.monotonic_ns()+2_000_000_000
	}

	point_turn :: proc "contextless" (g: ^Input_Group, d: ^Device_Input, discard := false) {
		if d.request <= 0 {
			if submit_input(d,protocol.POINTER_READ) != 0 { lose_points(g,d) }
			return
		}
		reply := collect_input(d)
		if d.claiming {
			if reply.kind != .Replied || reply.value <= 0 { lose_points(g,d); return }
			rt.close(d.endpoint)
			d^ = {endpoint=reply.value}
			if rt.invoke(abi.SYS_ENDPOINT_INFO,d.endpoint) != abi.REPLY_VALUE ||
			   rt.message().op != protocol.POINTER_READ { lose_points(g,d); return }
			start_points(g,d)
			return
		}
		if u8(d.barrier) != 0 {
			state: protocol.Point_State
			m := rt.message()
			if reply.kind != .Replied || reply.value != 0 || m.op != protocol.POINTER_READ || m.length != size_of(state) {
				lose_points(g,d)
				return
			}
			copy((cast(^[size_of(state)]u8)&state)[:],m.bytes[:size_of(state)])
			if !confirm_state(&points,d.barrier,state) { lose_points(g,d) }
			d.barrier = {}
			return
		}
		if reply.kind == .Unknown {
			// Cancel copied and pending work before asking this exact
			// driver for a separate state boundary. Never replay the read.
			revoke_points(g)
			if points.announced && !points.recovery.spent && points.recovery.cue.state == .Normal {
				notice(&points,.Checking)
				if submit_input(d,protocol.POINTER_READ,barrier=.Pause) == 0 { return }
			}
			lose_points(g,d)
			return
		}
		if reply.kind == .Rejected && reply.value == abi.CANCELLED { return }
		if reply.kind == .Replied && reply.value == abi.WOULD_BLOCK { return }
		if discard && reply.kind == .Replied { return }
		// Still validate late input, but never establish reader dependencies
		// from a relative report outside the confirmed window interval.
		inactive := points.window && !points.absolute && points.capture != .Active
		targets := nil if inactive else g
		if reply.kind != .Replied || !accept_points(&points,reply.value,rt.message(),rt.monotonic_ns(),targets) {
			lose_points(g,d)
		} else if points.recovery.cue.state != .Normal {
			filter_recovery(&points)
		} else if g.desktop <= 0 || g.scene <= 0 || inactive {
			revoke_points(g)
		}
	}

	key_turn :: proc "contextless" (g: ^Input_Group, keys, pointer: ^Device_Input, expired: bool) -> bool {
		if keys.request == 0 {
			rc := submit_input(keys,protocol.KEY_EVENT,expired)
			if rc == abi.NO_SPACE && pointer.request > 0 {
				// Refused before delivery. Preserve the keyboard's guaranteed
				// slot and never repeat a possibly accepted pointer read.
				lose_points(g,pointer)
				rc = submit_input(keys,protocol.KEY_EVENT,expired)
			}
			require(rc == 0)
			return false
		}
		snapshot := keys.snapshot
		reply := collect_input(keys)
		if reply.kind == .Unknown && reply.value == abi.CANCELLED { rt.exit(protocol.KEY_OVERDUE) }
		if reply.kind == .Rejected && reply.value == abi.CANCELLED { return false }
		if reply.kind != .Replied { rt.exit(1) }
		if reply.value == abi.WOULD_BLOCK {
			if snapshot { finish_key_check(&points.recovery) }
			return snapshot
		}
		require(reply.value == 0)
		if g.desktop > 0 && g.scene > 0 {
			s := &g.targets[g.selected]
			current: bool
			require(input_reports(s,rt.message(),snapshot,rt.monotonic_ns(),&points.recovery,&current,&points))
			if !current { return false }
			if snapshot { finish_key_check(&points.recovery) }
		}
		return snapshot
	}

	live_input :: proc "contextless" (g: ^Input_Group, device, reset: int) -> ! {
		keys := Device_Input{endpoint=device}
		pointer := Device_Input{endpoint=rt.handle(protocol.POINTER)}
		spare := rt.handle("spare")
		window := rt.handle(protocol.HOST_NOTICE)
		points.window = window > 0
		signal := 0
		probe: Room_Check
		flushing := false
		start_points(g,&pointer)
		prefer_keys := true
		publish_input(g)
		for {
			s := &g.targets[g.selected]
			check_key_interval(&points.recovery,s.generation)
			// Let a read already in progress finish before checking the
			// same device. No need to send busy on every turn of the read.
			if probe.signal != 0 { check_room(&probe,window,&keys,&pointer) }
			if signal > 0 && pointer.request == 0 {
				if !flushing && pointer.endpoint > 0 {
					if submit_input(&pointer,protocol.POINTER_READ,barrier=.Flush) != 0 { lose_points(g,&pointer) }
					flushing = true
				}
				if pointer.request == 0 {
					if rt.invoke(abi.SYS_OUT,window,0,signal) != 0 { rt.exit(1) }
					signal,flushing = 0,false
				}
			}
			if signal == 0 && spare > 0 && points.recovery.confirmed && points.recovery.cue.state == .Spare {
				claim_point(g,&pointer,spare)
				spare = 0
			}
			if signal == 0 && pointer.request == 0 && points.recovery.confirmed && points.recovery.cue.state == .Resume {
				if submit_input(&pointer,protocol.POINTER_READ,barrier=.Resume) != 0 { lose_points(g,&pointer) }
			}
			if keys.request == 0 && points.recovery.checking_keys {
				if submit_input(&keys,protocol.KEY_EVENT,true) != 0 { lose_points(g,&pointer) }
			}
			// A focus or READ handoff may reset the key interval. Finish
			// this bounded snapshot before accepting the handoff.
			watch: [7]int
			n := 0
			offer := spare if points.recovery.cue.state != .Spare else 0
			for h in ([7]int{device_watch(keys),device_watch(pointer),g.desktop,g.scene,offer,
			                 window if signal == 0 && probe.signal == 0 else 0,
			                 abi.SELF if keys.request == 0 else 0}) {
				if h > 0 { watch[n] = h; n += 1 }
			}
			due := keys.due if keys.request > 0 else s.due
			feedback := title_wake(&points)
			if feedback != 0 && feedback <= rt.monotonic_ns() {
				publish_input(g)
				feedback = 0
			}
			for when_due in ([4]int{pointer.due,point_due(&points),probe.until,feedback}) {
				if when_due > 0 && (due == 0 || when_due < due) { due = when_due }
			}
			ev: rt.Events
			rc: int
			if due == 0 { ev, rc = rt.wait_events(watch[:n]) }
			else { ev, rc = rt.wait_until(watch[:n],due) }
			if rc != 0 || rt.is_closed(&ev,device) { rt.exit(1) }
			capture := 0
			capture_ready := false
			if rt.is_ready(&ev,window) {
				signal = rt.invoke(abi.SYS_IN,window)
				if abi.capture_notice(signal) {
					capture,signal = signal,0
					capture_ready = g.desktop > 0 && g.scene > 0 && points.recovery.cue.state == .Normal
				} else if signal > 0 && signal&3 == 0 {
					probe = {signal=signal,until=rt.monotonic_ns()+16_000_000}
					signal = 0
					continue
				} else {
					host_boundary(g,&keys,&pointer,reset,signal)
					publish_input(g)
					continue
				}
			}
			now := rt.monotonic_ns()
			if pointer.endpoint > 0 && rt.is_closed(&ev,pointer.endpoint) { lose_points(g,&pointer) }
			if offer > 0 && rt.is_ready(&ev,offer) {
				lose_points(g,&pointer)
				if rt.is_closed(&ev,offer) { rt.close(offer); spare = 0 }
				else { notice(&points,.Spare) }
			}
			if expiry := point_due(&points); expiry > 0 && now >= expiry { revoke_points(g) }
			if rt.is_closed(&ev,g.desktop) || rt.is_closed(&ev,g.scene) {
				revoke_points(g)
				forget_read(&keys)
				if rt.is_closed(&ev,g.desktop) {
					rt.close(g.desktop)
					g.desktop = 0
					for &target in g.targets { target.fresh = 0 }
				}
				if g.scene > 0 { rt.close(g.scene); g.scene = 0 }
				require(reset_focus(g,reset,0) == 0)
				publish_input(g)
				continue
			}
			expired := s.due > 0 && now >= s.due
			key_ready := rt.is_ready(&ev,device_watch(keys)) ||
			             (keys.request > 0 && now >= keys.due) || (keys.request == 0 && expired)
			ptr_ready := rt.is_ready(&ev,device_watch(pointer)) || pointer.request > 0 && now >= pointer.due
			if probe.signal != 0 {
				if probe.signal&protocol.HOST_POINT != 0 {
					if ptr_ready && pointer.checking_room {
						finish_room(&probe,window,&pointer)
						ptr_ready = false
					} else if ptr_ready && pointer.request > 0 && probe.remaining > 0 {
						probe.remaining -= 1
					}
				} else if key_ready && keys.checking_room {
					finish_room(&probe,window,&keys)
					key_ready = false
				}
			}
			// Give each ready device one bounded turn. A completed key
			// snapshot containing modifier changes precedes a targeting reply.
			repeat := false
			if ptr_ready && !prefer_keys { point_turn(g,&pointer,signal > 0) }
			if key_ready { repeat = key_turn(g,&keys,&pointer,expired) }
			if ptr_ready && prefer_keys && pointer.endpoint > 0 { point_turn(g,&pointer,signal > 0) }
			if key_ready || ptr_ready { prefer_keys = !prefer_keys }
			if repeat { repeat_input(s,rt.monotonic_ns()) }
			reply := false
			if keys.request == 0 && (key_ready || rt.is_ready(&ev,abi.SELF)) {
				m, offers := rt.receive_offers(poll=true)
				if m != nil {
					rc = input_request(g,reset,m,offers)
					if rc < 0 { m^ = {} }
					reply = true
				}
			}
			publish_input(g)
			if reply { rt.reply(rc) }
			// Observe device loss and service closure first. This check
			// never submits a read or consumes either device's room.
			if capture != 0 {
				ready := capture_ready && pointer.endpoint > 0 && !pointer.claiming && g.desktop > 0 && g.scene > 0
				answer := capture_answer(&points,capture,ready)
				require(rt.invoke(abi.SYS_OUT,window,0,answer) == 0)
			}
		}
	}
}
