#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

when abi.OFFLINE_KIT {
	// Private per process. Only the input owner holds the device endpoint.
	// Only the scene owns a cursor and the visible geometry.
	points: Point_Stream
	scene_point: Scene_Point
	scene_cue, flight_cue: Pointer_Cue

	point_exchange :: proc "contextless" (g: ^Input_Group, m: ^abi.Message) -> int {
		if g.scene <= 0 || g.desktop <= 0 { return abi.CLOSED }
		a: Point_Answer
		copy((cast(^[size_of(a)]u8)&a)[:],m.bytes[:size_of(a)])
		m^ = {}
		now := rt.monotonic_ns()
		if a.version != POINT_VERSION { return abi.INVALID }
		if a.ticket != 0 {
			if !finish_points(&points,g,&a,now) { return abi.CANCELLED }
			return 0
		}
		if a.shown.serial != 0 {
			if a != (Point_Answer{version=POINT_VERSION,shown=a.shown}) { return abi.INVALID }
			return 0 if acknowledge_invitation(&points.recovery,a.shown) else abi.CANCELLED
		}
		if a != (Point_Answer{version=POINT_VERSION}) { return abi.INVALID }
		q: Point_Question
		if !ask_scene(&points,g,now,&q) { return abi.WOULD_BLOCK }
		m.length = size_of(q)
		copy(m.bytes[:],(cast(^[size_of(q)]u8)&q)[:])
		return 0
	}

	// No client call is involved in this exchange. A stalled input owner
	// must not pin the scene behind a question or an unacknowledged answer.
	point_call :: proc "contextless" (answer: ^Point_Answer) -> int {
		m := rt.message()
		m^ = {op=protocol.INPUT_FOCUS,length=size_of(answer^)}
		copy(m.bytes[:],(cast(^[size_of(answer^)]u8)answer)[:])
		h := rt.submit(scene_focus,abi.REPLY_VALUE)
		if h <= 0 { return h }
		ev, rc := rt.wait_until([]int{h},rt.monotonic_ns()+POINT_LIMIT_NS)
		result, err := rt.collect(h,rc != 0 || ev.expired)
		if err != 0 { rt.close(h); return err }
		if result.kind != .Replied { return abi.CANCELLED }
		return result.value
	}

	published_scene :: proc "contextless" (windows: ^Grid_Windows, surfaces: []Surface, frames: []Copy_Frame) -> Pointer_Scene {
		scene := Pointer_Scene{surfaces=surfaces, windows=windows^, header=64}
		for &id, i in scene.windows.ids {
			if frames[i].published == 0 || output_queue.revoked[i] || stopped_shells[i] {
				id = 0
			} else { scene.layouts[i] = u64(id) }
		}
		return scene
	}

	scene_points :: proc "contextless" (k: ^Keyboard, windows: ^Grid_Windows, extent: protocol.Extent,
	                                   surfaces: []Surface, frames: []Copy_Frame) {
		answer := Point_Answer{version=POINT_VERSION}
		if point_call(&answer) != 0 { return }
		m := rt.message()
		q: Point_Question
		if m.length != size_of(q) { return }
		copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:size_of(q)])
		scene := published_scene(windows,surfaces,frames)
		if !resolve_points(&scene_point,extent,&scene,k.revision,&q,&answer) { return }
		if point_call(&answer) != 0 { return }
		if q.cue != scene_cue {
			scene_cue = q.cue
			for s, i in surfaces {
				if s.visible && output_queue.cues[i] == .Serial { output_queue.cues[i] = indicators[i] }
			}
		}
	}

	// Sample all ready work, including an output already in flight.
	// At most one question turn before checking receiver and output again.
	wait_scene :: proc "contextless" (screen: int, k: ^Keyboard, windows: ^Grid_Windows, extent: protocol.Extent,
	                                 surfaces: []Surface, frames: []Copy_Frame, due := 0) -> rt.Events {
		watch := [4]int{abi.SELF,screen,0,0}
		n := 2
		if output_queue.request > 0 { watch[n] = output_queue.request; n += 1 }
		if scene_focus > 0 { watch[n] = scene_focus; n += 1 }
		ev: rt.Events
		rc: int
		if due > 0 { ev, rc = rt.wait_until(watch[:n],due) }
		else { ev, rc = rt.wait_events(watch[:n]) }
		require(rc == 0 && !rt.is_closed(&ev,screen))
		if rt.is_closed(&ev,scene_focus) {
			rt.close(scene_focus)
			scene_focus = 0
			flight_cue = {}
			scene_cue = {state=.Unavailable}
			for s, i in surfaces {
				if s.visible && output_queue.cues[i] == .Serial { output_queue.cues[i] = indicators[i] }
			}
			scene_point = {confirmed_at=scene_point.confirmed_at,pending={shape=protocol.CURSOR_HIDE},
			               flight=scene_point.flight,shown=scene_point.shown}
		} else if rt.is_ready(&ev,scene_focus) {
			scene_points(k,windows,extent,surfaces,frames)
		}
		return ev
	}
}
