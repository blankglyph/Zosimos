#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"
import term "os:terminal"

when abi.BULK {
	// One output operation. The two entries describe contributors to the
	// same switch, never a queue of successive images.
	output_queue: struct {
		request: int,
		cursor_after: int, // Absolute retry deadline for a refused paint.
		committing, sampled: bool,
		frames: [SCENE_SLOTS]Frame_Output,
		previous: [SCENE_SLOTS]Grid_Caret,
		cues: [SCENE_SLOTS]term.Input_Mode, // Serial means no pending grid cue.
		submitted: [SCENE_SLOTS]Retained_Cue,
		revoked, retry, confirm: [SCENE_SLOTS]bool,
		failed_focus: [SCENE_SLOTS]u64,
		prompt_route: [SCENE_SLOTS]u64,
		prompt_confirmed: bool,
		received, retained, staged: int,
	}
	when abi.GPU_TIMING {
		schedule: Output_Schedule
		SCHEDULE_OUTPUT :: #config(SCHEDULE_OUTPUT, false)

		plan_batch :: proc "contextless" (draining := false) -> int {
			q := &output_queue
			urgent, focused, full := draining, false, true
			for f, i in q.frames {
				if f.frame == nil { full = false }
				else if indicators[i] == .Focused { focused = true }
				if q.cues[i] != .Serial || q.confirm[i] || q.revoked[i] ||
				   (f.frame != nil && f.frame.activation != 0) { urgent = true }
			}
			// A focused paint can join a pending background update.
			// Never hold it to wait for more background work.
			plan_selection(&schedule, rt.monotonic_ns(), urgent || (focused && !full))
			return 0 if focused || full else schedule.trace.cutoff
		}
	}
	header_target: ^Surface
	synchronous_control: bool
	when OUTPUT_PACE_HZ > 0 {
		commit_clock: Commit_Clock
		pace_batch: bool
	}

	pending_view :: proc "contextless" () -> bool {
		for f, i in output_queue.frames {
			if f.frame != nil || output_queue.cues[i] != .Serial { return true }
		}
		return false
	}

	pending_batch :: proc "contextless" () -> bool {
		when abi.OFFLINE_KIT { if scene_point.pending != {} || floating.dirty { return true } }
		return pending_view()
	}

	// Use only the already-bound input service. A replacement cannot
	// confirm a frame from the previous route or authorize new input.
	confirm_prompt :: proc "contextless" (i: int, generation: u64) {
		report := rt.handle("prompt")
		if report <= 0 { output_queue.prompt_confirmed = true; return }
		if scene_focus <= 0 || stopped_shells[i] || indicators[i] != .Focused { return }
		route := protocol.Prompt_Route{protocol.FOCUS_VERSION, u8(i+1), generation}
		packet := transmute([size_of(route)]u8)route
		if rt.request(scene_focus, protocol.INPUT_FOCUS, string(packet[:])) != 0 { return }
		if rt.request(report, protocol.PROMPT_READY, string(packet[:2])) == 0 {
			rt.close(report)
			output_queue.prompt_confirmed = true
		}
	}

	// Wake only actual waiters. Leaving a paint grant permanently ready
	// would keep an otherwise idle renderer running.
	complete_batch :: proc "contextless" (screen: int, k: ^Keyboard, surfaces: []Surface, frames: []Copy_Frame) {
		q := &output_queue
		q.request, q.committing, q.sampled = 0, false, false
		when abi.OFFLINE_KIT {
			controls_presented()
			if scene_app.retry && !floating.windows[CLIENT_INDEX].parked { scene_app.retry = false; notify_client() }
			if scene_point.flight != {} {
				scene_point.shown, scene_point.flight = scene_point.flight, {}
			}
			if flight_cue.serial != 0 && flight_cue == scene_cue && scene_focus > 0 &&
			   (flight_cue.state == .Resume || flight_cue.state == .Spare) {
				ack := Point_Answer{version=POINT_VERSION,shown=flight_cue}
				_ = point_call(&ack)
			}
			flight_cue = {}
		}
		when abi.GPU_TIMING { schedule.trace = {} }
		for &entry, i in q.frames {
			if entry.frame != nil {
				f := &frames[i]
				when abi.OFFLINE_KIT { first := f.published == 0 }
				when abi.PRESENT_TRACE {
					if i == 1 { rt.invoke(abi.TRACE_FRAME, -int(entry.sequence), q.received, q.retained, q.staged) }
				}
				selection, ok := acknowledge_display(&entry, f, entry.sequence)
				require(ok)
				when abi.OFFLINE_KIT {
					if first && !q.revoked[i] { scene_point.confirmed_at[i] = u64(rt.monotonic_ns()) }
				}
				route := q.prompt_route[i]
				q.prompt_route[i] = 0
				if q.revoked[i] {
					f.published = 0
					q.revoked[i] = false
				} else if !q.prompt_confirmed && route != 0 && k.target == i+1 && surfaces[i].visible {
					confirm_prompt(i, route)
				} else if selection != 0 && selection == k.revision && k.target == 0 {
					require(change_focus(k, surfaces, i+1))
					if apply_focus(i+1) != 0 {
						q.failed_focus[i] = f.published
						require(change_focus(k, surfaces, 0))
						clear_indicators(screen, surfaces, frames)
					}
				}
			}
			when abi.OFFLINE_KIT {
				cue := q.submitted[i]
				q.submitted[i] = {}
				f := &frames[i]
				visible := surfaces[i].visible && (indicators[i] == .Focused || indicators[i] == .Retry_Shell)
				if confirm_retained(cue,k,f,visible) {
					require(change_focus(k,surfaces,i+1))
					if apply_focus(i+1) != 0 {
						require(change_focus(k,surfaces,0))
						clear_indicators(screen,surfaces,frames)
					}
				}
				// Wake a blocked view before the next cursor-only submission.
				// Its older base is usable again only after this acknowledgement.
				if q.retry[i] { q.cursor_after = rt.monotonic_ns()+2_000_000 }
			}
			if q.retry[i] || q.confirm[i] {
				require(rt.set_ready(PAINT+u64(i), true) == 0)
				q.retry[i], q.confirm[i] = false, false
			}
		}
	}

	begin_batch :: proc "contextless" (screen: int, k: ^Keyboard, surfaces: []Surface, frames: []Copy_Frame) {
		q := &output_queue
		require(q.request == 0 && !output_pending)
		when abi.GPU_TIMING {
			if schedule.trace.arrived == 0 { plan_batch(true) }
			schedule.trace.selected = rt.monotonic_ns()
		}
		batch := protocol.Output_Batch{version=protocol.OUTPUT_VERSION}
		when abi.OFFLINE_KIT {
			q.cursor_after = 0
			window_controls.flight = window_controls.cue
			batch.cursor = scene_point.pending
			scene_point.flight, scene_point.pending = batch.cursor, {}
		}
		// Terminal adapters update retained cues whether the output
		// uses fixed damage or a floating scene. Encode only fixed work.
		for i in 0..<len(q.frames) {
			s, f := &surfaces[i], &frames[i]
			participates := q.frames[i].frame != nil
			mode := q.cues[i]
			when abi.OFFLINE_KIT {
				if !floating.windows[i].parked || mode != .Serial { unpack_parked(i,s) }
			}
			q.cues[i] = .Serial
			if !s.visible || (!participates && mode == .Serial) { continue }
			previous := f.caret
			d: Damage
			first := participates && f.published == 0
			if participates {
				previous, d = q.previous[i], f.damage
				if first && mode == .Serial { mode = .Inactive }
				if f.activation != 0 { mode = .Focused }
				// READ can follow the switch that already showed this prompt.
				// check_bulk matched its exact published base. With no cue,
				// caret or body change there is no reason to flip again.
				if q.prompt_route[i] != 0 && mode == .Serial && previous == f.caret && d.count == 0 {
					continue
				}
			}
			header := false
			was_focused := indicators[i] == .Focused
			when abi.OFFLINE_KIT {
				if (mode == .Focused || mode == .Retry_Shell) && f.focus_request != 0 && f.published != 0 {
					image := q.frames[i].sequence if participates else f.published
					q.submitted[i] = {f.focus_request,image}
				}
			}
			if mode != .Serial && (abi.OFFLINE_KIT || first || mode != indicators[i] || f.activation != 0 || q.submitted[i].selection != 0) {
				when abi.OFFLINE_KIT { flight_cue = scene_cue }
				header_target = s
				draw_indicator(screen, i, s, f.caret, mode, true)
				header_target = nil
				header = true
			}
			when abi.OFFLINE_KIT {
				if floating.factory > 0 {
					floating.dirty = true
					// Selecting raises. A later image of the old selection
					// cannot cover a title already accepted by its press.
					if indicators[i] == .Focused && (!was_focused || q.submitted[i].selection != 0) { raise_window(&floating.members.order,i) }
					continue
				}
			}
			w := &batch.windows[i]
			if header { w.header = 1 }
			if was_focused && previous.version != 0 && (previous != f.caret || indicators[i] != .Focused) {
				record_damage(&d, {0,0,WIDTH,HEIGHT}, caret_area({}, previous))
			}
			for r in d.rects[:d.count] {
				body, valid := grid_content(r)
				if !valid { continue }
				w.body[w.count] = {u16(body.x),u16(body.y),u16(body.width),u16(body.height)}
				w.count += 1
			}
			if indicators[i] == .Focused { w.caret = caret_area({}, f.caret) }
			if w != {} {
				w.area = s.area
				when abi.GPU_TIMING { schedule.trace.windows += 1 }
			}
		}
		when abi.OFFLINE_KIT {
			if floating.factory > 0 && floating.dirty {
				begin_composition(screen,surfaces,frames,batch.cursor)
				return
			}
		}
		when OUTPUT_PACE_HZ > 0 { pace_batch = background_update(&batch) }
		if batch.windows == {} && batch.cursor == {} {
			// Only metadata or an inactive caret changed.
			when abi.PRESENT_TRACE { q.staged = rt.monotonic_ns() }
			complete_batch(screen, k, surfaces, frames)
			return
		}
		m := rt.message()
		m^ = {op=protocol.PRESENT, length=size_of(batch)}
		copy(m.bytes[:], (cast(^[size_of(batch)]u8)&batch)[:])
		when abi.OFFLINE_KIT {
			if batch.windows == {} { q.request = rt.submit(screen,abi.REPLY_VALUE) }
			else { q.request = rt.invoke(abi.BUFFER_SUBMIT,screen) }
		} else { q.request = rt.invoke(abi.BUFFER_SUBMIT,screen) }
		require(q.request > 0)
	}

	// Collection consumes exactly one generation of the waitable request.
	// A stage reply releases the CPU object. Only the second reply confirms
	// the fenced device operation. Any uncertain result stops this scene.
	advance_batch :: proc "contextless" (screen: int, k: ^Keyboard, surfaces: []Surface, frames: []Copy_Frame, draining := false) {
		q := &output_queue
		result, rc := rt.collect(q.request)
		when abi.OFFLINE_KIT {
			if floating.step != .Idle {
				require(rc == 0)
				if advance_composition(screen,result) {
					confirm_placements(surfaces)
					complete_batch(screen,k,surfaces,frames)
					confirm_client(&surfaces[CLIENT_INDEX],&frames[CLIENT_INDEX])
					confirm_tasks(k,surfaces)
					client_focus(k)
				}
				return
			}
		}
		require(rc == 0 && result.kind == .Replied && result.value == 0)
		if q.committing {
			when abi.GPU_TIMING {
				hint: protocol.Refresh_Hint
				m := rt.message()
				if !draining && m.length == size_of(hint) {
					copy((cast(^[size_of(hint)]u8)&hint)[:], m.bytes[:m.length])
				}
				record_delivery(&schedule, hint, rt.monotonic_ns())
			}
			complete_batch(screen, k, surfaces, frames)
			return
		}
		when abi.PRESENT_TRACE || OUTPUT_PACE_HZ > 0 {
			q.staged = rt.monotonic_ns()
			due := 0
			interrupted := false
			when OUTPUT_PACE_HZ > 0 {
				if pace_batch && !draining {
					due = commit_deadline(&commit_clock, q.staged, OUTPUT_PACE_HZ)
					if due != 0 {
						// No loan or incoming call is held here. On any new
						// work submit immediately, then resume the receiver.
						events, status := rt.wait_until([]int{abi.SELF, screen}, due)
						require(status == 0 && !rt.is_closed(&events, screen))
						interrupted = !events.expired
					}
				} else { commit_clock = {} }
			}
			when abi.PRESENT_TRACE {
				if q.frames[1].frame != nil {
					rt.invoke(abi.TRACE_FRAME, 0, 5+int(interrupted), int(q.frames[1].sequence), due)
				}
			}
		}
		m := rt.message()
		m^ = {op=protocol.PRESENT,length=len(protocol.PRESENT_COMMIT)}
		copy(m.bytes[:], transmute([]u8)string(protocol.PRESENT_COMMIT))
		when abi.GPU_TIMING {
			m.length = size_of(schedule.trace)
			copy(m.bytes[:], (cast(^[size_of(schedule.trace)]u8)&schedule.trace)[:])
		}
		q.request = rt.submit(screen, abi.REPLY_VALUE)
		require(q.request > 0)
		q.committing = true
	}

	// A layout or failure panel recycles retained storage. Drain before
	// touching it, preserving the incoming IPC page across collections.
	drain_output :: proc "contextless" (screen: int, k: ^Keyboard, surfaces: []Surface, frames: []Copy_Frame,
	                                    eligible: ^Grid_Windows = nil) {
		when OUTPUT_PACE_HZ > 0 { commit_clock = {} }
		when abi.GPU_TIMING {
			schedule.hint = {}
			if output_queue.request == 0 && pending_batch() { plan_batch(true) }
		}
		saved := rt.message()^
		for pending_batch() || output_queue.request > 0 {
			if output_queue.request == 0 { begin_batch(screen, k, surfaces, frames); continue }
			if eligible == nil {
				require(rt.wait_any([]int{output_queue.request}) > 0)
			} else {
				when abi.OFFLINE_KIT {
					ev := wait_scene(screen,k,eligible,floating.extent,surfaces,frames,closing=true)
					if !rt.is_ready(&ev,output_queue.request) { continue }
				}
			}
			advance_batch(screen, k, surfaces, frames, draining=true)
			// The old reader has finished. New motion and cues belong to
			// the correction and cannot keep the old layout alive.
			if eligible != nil && output_queue.request == 0 { break }
		}
		rt.message()^ = saved
	}

	receive_scene :: proc "contextless" (screen: int, k: ^Keyboard, surfaces: []Surface, frames: []Copy_Frame,
	                                    windows: ^Grid_Windows, extent: protocol.Extent) -> (^abi.Message, int) {
		q := &output_queue
		for {
			if q.request == 0 {
				// A terminal can move under a stationary pointer when its peer
				// closes. Re-evaluate after publication, even without new motion.
				when abi.OFFLINE_KIT {
					if floating.factory > 0 { offer_geometry(surfaces) }
					if scene_point.last.shape > protocol.CURSOR_HIDE {
						scene := published_scene(windows,surfaces,frames)
						pixel := scene_point.last.pixel
						scene_hover(&scene_point,&scene,pixel,grid_hit(&scene,pixel))
					}
				}
				// One poll after wakeup can repeatedly beat the renderer to
				// the CPU. Let it retry while still serving input and control.
				// Motion cannot renew the deadline or delay a hide or cue.
				due := 0
				when abi.OFFLINE_KIT {
					if q.cursor_after > 0 && scene_point.pending != {} &&
					   scene_point.pending.shape != protocol.CURSOR_HIDE &&
					   !pending_view() && rt.monotonic_ns() < q.cursor_after {
						due = q.cursor_after
					}
				}
				if !pending_batch() || due > 0 {
					when abi.OFFLINE_KIT {
						ev := wait_scene(screen,k,windows,extent,surfaces,frames,due)
						if rt.is_ready(&ev,abi.SELF) {
							if m, n := rt.receive_offers(poll=true); m != nil { return m,n }
						}
						continue
					} else { return rt.receive_offers() }
				}
				when abi.GPU_TIMING {
					due := plan_batch()
					when SCHEDULE_OUTPUT {
						if due > rt.monotonic_ns() {
							events, rc := rt.wait_until([]int{abi.SELF, screen}, due)
							require(rc == 0 && !rt.is_closed(&events, screen))
							if !events.expired {
								if m, n := rt.receive_offers(poll=true); m != nil { return m, n }
							}
						}
					}
				}
				// Sample the shared receiver once. Include a ready sibling
				// without waiting for one or starving output on busy input.
				if !q.sampled {
					q.sampled = true
					if m, n := rt.receive_offers(poll=true); m != nil { return m, n }
				}
				begin_batch(screen, k, surfaces, frames)
				continue
			}
			events: rt.Events
			when abi.OFFLINE_KIT {
				events = wait_scene(screen,k,windows,extent,surfaces,frames)
			} else {
				rc: int
				events, rc = rt.wait_events([]int{abi.SELF, q.request, screen})
				require(rc == 0 && !rt.is_closed(&events, screen))
			}
			if rt.is_ready(&events, q.request) {
				advance_batch(screen, k, surfaces, frames)
			} else if m, n := rt.receive_offers(poll=true); m != nil {
				when OUTPUT_PACE_HZ > 0 { pace_batch = false }
				return m, n
			}
		}
	}

	forget_paint :: proc "contextless" (i: int) {
		q := &output_queue
		when abi.OFFLINE_KIT {
			if floating.factory > 0 { retire_grid_size(i) }
		}
		q.submitted[i] = {}
		q.cues[i] = .Serial
		q.revoked[i] = q.frames[i].frame != nil
		q.retry[i], q.confirm[i] = false, false
		require(rt.set_ready(PAINT+u64(i), false) == 0)
	}

	accept_paint :: proc "contextless" (i: int, f: ^Copy_Frame, s: ^Surface, m: ^abi.Message) {
		q := &output_queue
		require(rt.set_ready(m.op, false) == 0)
		if m.length == size_of(u64) {
			sequence: u64
			copy((cast(^[size_of(sequence)]u8)&sequence)[:], m.bytes[:m.length])
			m^ = {}
			if sequence == 0 || f.published != sequence { rt.reply(abi.DENIED) }
			else { rt.reply(abi.CLOSED if q.failed_focus[i] == sequence else 0) }
			return
		}
		if q.request != 0 || q.frames[i].frame != nil {
			q.retry[i] = true
			m^ = {}
			rt.reply(abi.WOULD_BLOCK)
			return
		}
		when abi.PRESENT_TRACE { received := rt.monotonic_ns() }
		q.previous[i] = f.caret
		rc, sequence := receive_bulk(&q.frames[i], f, s, m)
		when abi.PRESENT_TRACE {
			if i == 1 && sequence > 0 { q.received, q.retained = received, rt.monotonic_ns() }
		}
		m^ = {}
		// Release the renderer immediately after the last source copy.
		// This token can name the next base only once the switch succeeds.
		rt.reply(int(sequence) if sequence > 0 else rc)
	}
}
