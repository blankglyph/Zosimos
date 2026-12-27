package compositor

import "os:gesture"
import "os:protocol"

// One primary hold on the front window's trusted frame, from the press to
// its release. The input owner keeps delivery and capture. Results here
// only propose content bounds to the window's existing geometry record.
Frame_Drag :: struct {
	target: Adjust_Target,
	hit: Frame_Hit,
	press: Point,
	adjust: Frame_Adjust, // Empty until the hold becomes a drag.
	work: protocol.Rect,
	metrics: Frame_Metrics,
}

// A title grip has no edges. Neither does the padding around a narrow
// client, which belongs to the system but is not a control.
@(private)
frame_grip :: proc "contextless" (scene: ^Frame_Scene, hit: Frame_Hit, pixel: Point) -> bool {
	front := scene.layout.count-1
	return front >= 0 && hit.hit.frame && !hit.menu &&
	       u64(hit.hit.window) == scene.layout.windows[front].key && hit == frame_hit(scene,pixel) &&
	       (hit.edges != {} || pixel[1] < scene.views[front].content.area.y)
}

// Pass the hit from confirmed_frame_hit, checked against the pending scene
// and preview masks. A disputed pixel then cannot start a hold. Nothing
// moves yet. Raising or focusing a window is a separate action.
press_frame :: proc "contextless" (d: ^Frame_Drag, target: Adjust_Target, hit: Frame_Hit, pixel: Point,
                                  ws: ^Mode_Workspace, scene: ^Frame_Scene) -> bool {
	if d.target != {} || hit.hit.window != target.window || !frame_grip(scene,hit,pixel) ||
	   !adjust_target_valid(target,ws,scene) { return false }
	d^ = {target=target,hit=hit,press=pixel}
	return true
}

// Measure from the press and the starting bounds every time. Clamping, a
// reversal or a newly confirmed size then cannot shift the grab point.
@(private)
drag_bounds :: proc "contextless" (d: ^Frame_Drag, start: protocol.Rect, point: gesture.Point) -> protocol.Rect {
	a := &d.adjust
	pos := [2]i64{i64(start.x),i64(start.y)}
	size := [2]i64{i64(start.width),i64(start.height)}
	near, far := [2]Frame_Edge{.Left,.Top}, [2]Frame_Edge{.Right,.Bottom}
	for i in 0..<2 {
		// Any further displacement has already reached a limit.
		delta := clamp(point[i],-i64(max(u32)),2*i64(max(u32)))-i64(d.press[i])
		if a.operation == .Move {
			pos[i] = clamp(pos[i]+delta,a.low[i],a.high[i]-size[i])
		} else if near[i] in a.edges {
			end := pos[i]+size[i]
			size[i] = clamp(size[i]-delta,a.minimum[i],min(a.maximum[i],end-a.low[i]))
			pos[i] = end-size[i]
		} else if far[i] in a.edges {
			size[i] = clamp(size[i]+delta,a.minimum[i],min(a.maximum[i],a.high[i]-pos[i]))
		}
	}
	return {u32(pos[0]),u32(pos[1]),u32(size[0]),u32(size[1])}
}

// Used by frame_event. A result does not say which hold it came from, so
// one kept until after the next press would finish the wrong drag.
// Feed each recognized result with its own position in output pixels, even
// outside the output. The release position decides the final bounds. True
// means the geometry accepted a proposal. A click never reaches it.
drag_frame :: proc "contextless" (d: ^Frame_Drag, result: gesture.Result, point: gesture.Point, current: Adjust_Target,
                                 ws: ^Mode_Workspace, scene: ^Frame_Scene, g: ^Window_Geometry) -> bool {
	if d.target == {} { return false }
	if d.adjust.target == {} {
		if result == .None || result == .Press { return false }
		// The pressed control must still be under the original position.
		operation := Adjust_Action.Resize if d.hit.edges != {} else Adjust_Action.Move
		if result != .Drag_Start || current != d.target || !frame_grip(scene,d.hit,d.press) ||
		   !begin_frame_adjust(&d.adjust,d.target,operation,ws,scene,g,d.hit.edges) {
			d^ = {}
			return false
		}
		d.work, d.metrics = scene.work, scene.metrics
	}
	if !adjust_owns(&d.adjust,g) {
		d^ = {}
		return false
	}
	live := current == d.target && scene.work == d.work && scene.metrics == d.metrics
	#partial switch result {
	case .None, .Press:
		if live { return false }
	case .Drag_Start, .Drag, .Drag_End:
	case: live = false
	}
	if !live {
		// Lost tracking or authority asks for nothing more. Keep whatever
		// was last confirmed and leave submitted work quarantined.
		d^ = {}
		cancel_geometry(g)
		return false
	}
	area, final := drag_bounds(d,g.origin,point), result == .Drag_End
	if final { d^ = {} }
	return preview_geometry(g,area,final)
}

// Escape requests the starting bounds through ordinary admission, even if a
// submitted size still lands. Later motion and the release do nothing.
escape_frame_drag :: proc "contextless" (d: ^Frame_Drag, current: Adjust_Target, g: ^Window_Geometry) -> bool {
	owned, live := adjust_owns(&d.adjust,g), current == d.target
	d^ = {}
	if owned && live { return escape_geometry(g) }
	if owned { cancel_geometry(g) }
	return false
}

// The controller's one primary pointer stream and the frame hold it may
// have started. Both change in the same call, so no result can outlive its
// hold. Keep one record for the session, not one per window or press.
Frame_Input :: struct {
	button: gesture.Recognizer,
	drag: Frame_Drag,
}

// Call once for each authorized primary event, in the order received, with
// its own position in output pixels. An older input generation is ignored.
// During a hold, g is the pressed window's geometry. True means it accepted
// a proposal. For Escape, call escape_frame_drag on f.drag. The button then
// stays down here until its real release.
frame_event :: proc "contextless" (f: ^Frame_Input, e: gesture.Event, current: Adjust_Target, ws: ^Mode_Workspace,
                                  scene, pending: ^Frame_Scene, feedback: ^Preview_Output, g: ^Window_Geometry) -> bool {
	// A hold ends with the authority it started under, even before it moves.
	if f.drag.target != {} && f.drag.target != current { drop_frame_input(f,g) }
	_ = gesture.reconcile(&f.button,current.input,TRACK_SETTINGS)
	if e.button != protocol.POINTER_LEFT { return false }
	result := gesture.consume(&f.button,e)
	if result != .Press { return drag_frame(&f.drag,result,e.point,current,ws,scene,g) }
	for v, i in e.point { if v < 0 || v >= i64(scene.extent[i]) { return false } }
	pixel := Point{u32(e.point[0]),u32(e.point[1])}
	press_frame(&f.drag,current,confirmed_frame_hit(scene,pending,pixel,feedback),pixel,ws,scene)
	return false
}

// Tracking or authority is gone. Do not wait for a release that may never
// come. A button still down cannot act again until it is pressed afresh.
// Geometry already taken over by another adjustment is left alone.
drop_frame_input :: proc "contextless" (f: ^Frame_Input, g: ^Window_Geometry) {
	if adjust_owns(&f.drag.adjust,g) { cancel_geometry(g) }
	f^ = {}
}
