package compositor

import "os:gesture"

// Synthetic client for routing diagnostics. An unchanged document wraps
// at a new column count. The offset plus one names a stable character
// only for this exercise. Real edits need live document anchors.
Probe_Text :: struct { columns, length: u64 }

probe_text_hit :: proc "contextless" (text: ^Probe_Text, pixel: gesture.Point) -> u64 {
	if pixel[0] < 0 || pixel[1] < 0 { return 0 }
	x, y := u64(pixel[0])/10, u64(pixel[1])/20
	if x >= text.columns || y >= text.length { return 0 }
	offset := y*text.columns+x
	return offset+1 if offset < text.length else 0
}

probe_text_live :: proc "contextless" (text: ^Probe_Text, id: u64) -> bool {
	return id > 0 && id <= text.length
}

probe_reflow :: proc "contextless" (route: Pointer_Route) -> bool {
	box := Event_Inbox{drag_distance=4}
	order: Event_Order
	host: Pointer_Boundary
	history: gesture.Layout_History(Probe_Text)
	r: gesture.Recognizer
	g := route.generation
	gesture.reconcile(&r, g, {4,3,100})
	if !arm_pointer(&host,&box,{route,7},false,false) ||
	   !gesture.confirm_layout(&history,pointer_status(&box),{40,120}) { return false }
	hit := Pointer_Hit{route.window,{50,40},false,7}
	if boundary_press(&host,&box,host.binding,1,hit,route.window) != .Deliver { return false }
	down := Input_Event{kind=.Button_Down,generation=g,mapping=7,point={50,40},time_ns=1}
	batch: [1]Input_Event
	if admit_event(&order,&box,down) != .Queued || read_events(&box,batch[:]) != 1 { return false }
	// Delay dispatch until a confirmed reflow. A copy is never current
	// by generation alone. Only the client can recover its old meaning.
	if !confirm_reflow(&host,&box,host.binding,8) || event_current(&box,batch[0]) ||
	   admit_event(&order,&box,down) != .Stale ||
	   !gesture.confirm_layout(&history,pointer_status(&box),{30,120}) { return false }
	e := batch[0]
	if gesture.consume_mapped(&r,&history,pointer_status(&box),e.mapping,
	   {.Press,e.generation,e.time_ns,e.point,1,0},probe_text_hit,probe_text_live) != .Press ||
	   r.held.item != 86 || probe_text_hit(&history.now,e.point) != 66 { return false }

	// Move the selection endpoint in the new layout. Retire the old
	// layout after resolving the anchor, then end the drag normally.
	if admit_event(&order,&box,{kind=.Absolute,generation=g,mapping=8,point={60,40},time_ns=2}) != .Queued ||
	   read_events(&box,batch[:]) != 1 { return false }
	e = batch[0]
	endpoint: u64
	if gesture.consume_mapped(&r,&history,pointer_status(&box),e.mapping,
	   {.Move,e.generation,e.time_ns,e.point,1,0},probe_text_hit,probe_text_live,&endpoint) != .Drag_Start ||
	   r.held.item != 86 || endpoint != 67 { return false }
	surface := [1]Surface{{area={0,0,320,300},visible=true}}
	scene := Pointer_Scene{surfaces=surface[:],layouts={9,0,0}}
	scene.windows.ids[0] = route.window
	if !confirm_reflow(&host,&box,host.binding,9) ||
	   !gesture.confirm_layout(&history,pointer_status(&box),{32,120}) ||
	   !boundary_release(&host,&box,host.binding,1,&scene,nil) ||
	   admit_event(&order,&box,{kind=.Button_Up,generation=g,mapping=9,point={60,40},time_ns=3}) != .Queued ||
	   read_events(&box,batch[:]) != 1 { return false }
	e = batch[0]
	return gesture.consume_mapped(&r,&history,pointer_status(&box),e.mapping,
	       {.Release,e.generation,e.time_ns,e.point,1,0},probe_text_hit,probe_text_live) == .Drag_End
}
