#+build !freestanding
package compositor

import "core:testing"

arm_test_pointer :: proc(t: ^testing.T, box: ^Event_Inbox, relative := false) -> Pointer_Boundary {
	p: Pointer_Boundary
	box.drag_distance = 4
	testing.expect(t, bind_events(box, .Keys, 1))
	testing.expect(t, arm_pointer(&p, box, {{1,2},3}, false, true, relative))
	return p
}

test_drag :: proc(t: ^testing.T, box: ^Event_Inbox) -> Pointer_Boundary {
	p := arm_test_pointer(t, box)
	testing.expect(t, boundary_press(&p, box, p.binding, 7, {window=1,mapping=3}, 1) == .Deliver)
	order: Event_Order
	for e in ([3]Input_Event{
		{kind=.Key_Down,generation=1,code=42},
		{kind=.Button_Down,generation=2,mapping=3},
		{kind=.Absolute,generation=2,mapping=3,point={10,0}},
	}) { testing.expect(t, admit_event(&order, box, e) == .Queued) }
	return p
}

@(test)
drag_continuity_requires_current_press_and_mapping_on_both_crossings :: proc(t: ^testing.T) {
	for entering in ([2]bool{false,true}) {
		for proof in ([]Drag_Continuity{
			{}, {{{1,2},3},6}, {{{2,2},3},7}, {{{1,1},3},7}, {{{1,2},4},7},
		}) {
			box: Event_Inbox
			p := test_drag(t, &box)
			b := p.binding
			if entering { testing.expect(t, cross_viewport(&p, &box, false, {b,7})) }
			testing.expect(t, !cross_viewport(&p, &box, entering, proof))
			testing.expect(t, p.phase == .Suspended && !box.queues[.Pointer].active)
			testing.expect(t, !boundary_release(&p, &box, b, 7, nil, nil))
			testing.expect(t, box.queues[.Keys].active && box.queues[.Keys].count == 1)
		}
	}
}

@(test)
outside_release_revokes_without_a_click_or_drop :: proc(t: ^testing.T) {
	box: Event_Inbox
	p := test_drag(t, &box)
	b := p.binding
	batch: [3]Input_Event
	testing.expect(t, read_events(&box, batch[:]) == 3)
	testing.expect(t, cross_viewport(&p, &box, false, {b,7}))
	testing.expect(t, boundary_press(&p, &box, b, 8, {window=2}, 1) == .Ignore)
	_, exposed := boundary_motion(&p, &box, b, nil, nil, {max(u32),0})
	testing.expect(t, !exposed && p.phase == .Outside_Drag)
	testing.expect(t, !boundary_release(&p, &box, b, 7, nil, nil))
	testing.expect(t, p.phase == .Suspended && !event_current(&box, batch[1]))
	testing.expect(t, event_current(&box, batch[0]) && read_events(&box, batch[:]) == 0)
}

@(test)
only_a_delivered_drag_can_cross_the_viewport :: proc(t: ^testing.T) {
	for target in ([]Window_Id{0,1,2}) {
		box: Event_Inbox
		p := arm_test_pointer(t, &box)
		boundary_press(&p, &box, p.binding, 1, {window=target,mapping=3}, 1)
		testing.expect(t, !cross_viewport(&p, &box, false, {p.binding,1}))
	}
	box: Event_Inbox
	p := test_drag(t, &box)
	b := p.binding
	testing.expect(t, cross_viewport(&p, &box, false, {b,7}))
	testing.expect(t, cross_viewport(&p, &box, true, {b,7}))
	scene := Pointer_Scene{surfaces=[]Surface{{area={0,0,10,10},visible=true}},layouts={3,0,{}}}
	bind_window(&scene.windows,0)
	testing.expect(t, boundary_release(&p, &box, b, 7, &scene, nil))
	testing.expect(t, !boundary_release(&p, &box, b, 7, nil, nil))
}

@(test)
host_loss_invalidates_both_streams_and_suppresses_inherited_holds :: proc(t: ^testing.T) {
	for loss in ([]Pointer_Loss{.Focus,.Unmap,.Disconnect,.Service}) {
		box: Event_Inbox
		p := test_drag(t, &box)
		old := p.binding
		interrupt_pointer(&p, &box, loss)
		testing.expect(t, !box.queues[.Keys].active && !box.queues[.Pointer].active)
		testing.expect(t, !arm_pointer(&p, &box, old, false, true))
		testing.expect(t, bind_events(&box, .Keys, 3))
		testing.expect(t, !arm_pointer(&p, &box, old, false, true))
		fresh := Pointer_Binding{{1,4},5}
		testing.expect(t, arm_pointer(&p, &box, fresh, true, true))
		testing.expect(t, !boundary_release(&p, &box, old, 7, nil, nil))
		testing.expect(t, boundary_press(&p, &box, fresh, 1, {window=1,mapping=5}, 1) == .Ignore)
		testing.expect(t, !boundary_release(&p, &box, fresh, 0, nil, nil))
		testing.expect(t, boundary_press(&p, &box, fresh, 2, {window=1,mapping=5}, 1) == .Deliver)
		testing.expect(t, !boundary_release(&p, &box, fresh, 1, nil, nil))
		scene := Pointer_Scene{surfaces=[]Surface{{area={0,0,10,10},visible=true}},layouts={5,0,{}}}
		bind_window(&scene.windows,0)
		testing.expect(t, boundary_release(&p, &box, fresh, 2, &scene, nil))
	}
}

@(test)
capture_needs_fresh_authorization_and_never_fires_on_acquisition :: proc(t: ^testing.T) {
	box: Event_Inbox
	p := arm_test_pointer(t, &box, true)
	hit := Pointer_Hit{window=1,mapping=3}
	testing.expect(t, boundary_press(&p, &box, p.binding, 1, hit, 2, true) == .Ignore)
	testing.expect(t, p.phase == .Inside && !boundary_release(&p, &box, p.binding, 1, nil, nil))
	for g in ([]u64{2,3}) {
		b := Pointer_Binding{{1,g},3}
		if g == 3 { testing.expect(t, arm_pointer(&p, &box, b, false, true, true)) }
		testing.expect(t, p.phase == .Inside && !relative_motion_allowed(&p, &box, b, 1))
		if g == 3 {
			testing.expect(t, boundary_press(&p, &box, b, 1, hit, 1) == .Ignore)
			testing.expect(t, !boundary_release(&p, &box, b, 1, nil, nil))
		}
		testing.expect(t, boundary_press(&p, &box, b, 2, hit, 1, true) == .Ignore)
		testing.expect(t, p.phase == .Captured && !boundary_release(&p, &box, b, 2, nil, nil))
		testing.expect(t, relative_motion_allowed(&p, &box, b, 1))
		testing.expect(t, boundary_press(&p, &box, b, 3, {}, 1) == .Deliver)
		if g == 2 { interrupt_pointer(&p, &box, .Grab) }
		else { testing.expect(t, !relative_motion_allowed(&p, &box, b, 2)) }
		testing.expect(t, !boundary_release(&p, &box, b, 3, nil, nil) && p.phase == .Suspended)
		testing.expect(t, box.queues[.Keys].active)
	}
}

@(test)
lost_mapping_and_independent_revocation_end_drag :: proc(t: ^testing.T) {
	for revoke in ([2]bool{false,true}) {
		box: Event_Inbox
		p := test_drag(t, &box)
		b := p.binding
		if revoke { cancel_events(&box, .Pointer) }
		_, valid := boundary_motion(&p, &box, b, nil, nil, {})
		testing.expect(t, !valid && p.phase == .Suspended && box.queues[.Keys].active)
		testing.expect(t, !boundary_release(&p, &box, b, 7, nil, nil))
	}
}

@(test)
copied_press_preserves_text_anchor_across_confirmed_reflow :: proc(t: ^testing.T) {
	testing.expect(t, probe_reflow({1,2}))
}

@(test)
pending_reflow_suppresses_disputed_content_but_preserves_trusted_header :: proc(t: ^testing.T) {
	stack := []Surface{{area={0,0,400,300},visible=true}}
	scene := Pointer_Scene{surfaces=stack, header=10, layouts={3,0,{}}}
	owner := bind_window(&scene.windows, 0)
	pending := scene
	testing.expect(t, pointer_hit(&scene,&pending,{50,40}).window == owner)
	pending.layouts[0] = 4
	hit := pointer_hit(&scene,&pending,{50,40})
	testing.expect(t, hit == {} && pointer_hit(&scene,&pending,{50,5}).frame)
	box: Event_Inbox
	p := arm_test_pointer(t, &box)
	b := p.binding
	testing.expect(t, boundary_press(&p,&box,b,1,hit,owner) == .Ignore)
	testing.expect(t, confirm_reflow(&p,&box,b,4))
	testing.expect(t, !boundary_release(&p,&box,p.binding,1, nil, nil))
	testing.expect(t, !confirm_reflow(&p,&box,b,5) && !confirm_reflow(&p,&box,p.binding,3))
	testing.expect(t, boundary_press(&p,&box,p.binding,2,pointer_hit(&scene,nil,{50,40}),owner) == .Ignore)
	testing.expect(t, !boundary_release(&p,&box,p.binding,2, nil, nil))
	testing.expect(t, boundary_press(&p,&box,p.binding,3,pointer_hit(&pending,nil,{50,40}),owner) == .Deliver)
	_, valid := boundary_motion(&p,&box,p.binding,&pending,&scene,{50,40})
	testing.expect(t, !valid && !boundary_release(&p,&box,p.binding,3, nil, nil) && box.queues[.Keys].active)
}

@(test)
captured_aim_is_independent_of_content_reflow :: proc(t: ^testing.T) {
	box: Event_Inbox
	p := arm_test_pointer(t, &box, true)
	b := p.binding
	testing.expect(t, boundary_press(&p,&box,b,1,{window=1,mapping=3},1,true) == .Ignore)
	testing.expect(t, !boundary_release(&p,&box,b,1, nil, nil))
	order: Event_Order
	for i in 1..=120 {
		testing.expect(t, !confirm_reflow(&p,&box,b,u64(i+3)) && relative_motion_allowed(&p,&box,b,1))
		result := admit_event(&order,&box,{kind=.Relative,generation=2,mapping=3,point={1,0},combine=true})
		testing.expect(t, result == .Combined || i == 1 && result == .Queued)
	}
	out: [1]Input_Event
	testing.expect(t, read_events(&box,out[:]) == 1 && out[0].point[0] == 120 && event_current(&box,out[0]))
	interrupt_pointer(&p,&box,.Grab)
	testing.expect(t, !event_current(&box,out[0]))
}

@(test)
stationary_release_during_reflow_revokes_copied_press :: proc(t: ^testing.T) {
	scene := Pointer_Scene{surfaces=[]Surface{{area={0,0,400,300},visible=true}},layouts={3,0,{}}}
	id := bind_window(&scene.windows,0)
	pending := scene
	pending.layouts[0] = 4
	box: Event_Inbox
	p := arm_test_pointer(t, &box)
	b := p.binding
	hit := pointer_hit(&scene,nil,{50,40})
	testing.expect(t, boundary_press(&p,&box,b,1,hit,id) == .Deliver)
	order: Event_Order
	testing.expect(t, admit_event(&order,&box,{kind=.Button_Down,generation=2,mapping=3,point={50,40}}) == .Queued)
	batch: [1]Input_Event
	testing.expect(t, read_events(&box,batch[:]) == 1 && event_current(&box,batch[0]))
	testing.expect(t, !boundary_release(&p,&box,b,1,&scene,&pending))
	testing.expect(t, !event_current(&box,batch[0]) && p.phase == .Suspended && box.queues[.Keys].active)
}
