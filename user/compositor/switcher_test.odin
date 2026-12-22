#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(private)
single_display :: proc(scene, input: u64, focused: Window_Id, items: []Switch_Item) -> Switch_Context {
	for &item in items { item.workspace, item.display = 1,1 }
	return {scene,input,focused,items,{}}
}

@(test)
switch_follows_deliberate_activation_and_freezes_order :: proc(t: ^testing.T) {
	s: Window_Switch
	view := single_display(3,9,10,[]Switch_Item{{id=11},{id=12},{id=10},{id=13}})
	h := Frame_History{generation=3}
	h.recent[0], h.recent[1], h.recent[2] = 10,12,11
	testing.expect(t,step_switch(&s,view,&h,.Forward) && switch_highlight(&s,view).id == 12)
	// New arrivals, raises and a changed history cannot reorder a gesture.
	view = single_display(3,9,10,[]Switch_Item{{id=14},{id=13},{id=12},{id=11},{id=10}})
	h.recent[1], h.recent[2] = 11,12
	testing.expect(t,step_switch(&s,view,&h,.Forward) && switch_highlight(&s,view).id == 11)
	testing.expect(t,step_switch(&s,view,&h,.Backward) && switch_highlight(&s,view).id == 12)
	choice := finish_switch(&s,view,.Commit)
	request, ok := switch_selection(&s,choice,view)
	testing.expect(t,ok && request.kind == .Window && request.window == 12 && h.recent[0] == 10)
	_, replay := switch_selection(&s,choice,view)
	testing.expect(t,!replay && switch_highlight(&s,view) == {})
}

@(test)
switch_dropped_highlight_requires_another_deliberate_step :: proc(t: ^testing.T) {
	s: Window_Switch
	h: Frame_History
	view := single_display(4,15,10,[]Switch_Item{{id=10},{id=11},{id=12}})
	testing.expect(t,step_switch(&s,view,&h,.Forward))
	old := s
	view.items[1].id = 55
	testing.expect(t,finish_switch(&s,view,.Commit) == {})
	testing.expect(t,switch_highlight(&old,view) == {})
	view.items[1].id = 11
	testing.expect(t,switch_highlight(&old,view) == {})
	testing.expect(t,step_switch(&old,view,&h,.Forward) && finish_switch(&old,view,.Commit).item.id == 12)
}

@(test)
switch_minimized_history_and_single_use_restore :: proc(t: ^testing.T) {
	_, scene := setup_mode(t,1)
	h: Frame_History
	testing.expect(t,remember_frame(&h,&scene,9) && remember_frame(&h,&scene,10))
	scene.layout.windows[0] = scene.layout.windows[1]
	scene.layout.count = 1
	scene.layout.revision += 1
	testing.expect(t,remember_frame(&h,&scene,0,[]Window_Id{9}) && h.recent[1] == 9)
	testing.expect(t,!remember_frame(&h,&scene,9,[]Window_Id{9}) && !remember_frame(&h,&scene,0,[]Window_Id{10}))
	s: Window_Switch
	view := single_display(3,2,10,[]Switch_Item{{id=10},{id=11},{id=9,minimized=true}})
	testing.expect(t,step_switch(&s,view,&h,.Forward) && switch_highlight(&s,view).minimized)
	choice := finish_switch(&s,view,.Commit)
	_, early := switch_selection(&s,choice,view)
	testing.expect(t,!early && choice.item.id == 9 && choice.item.minimized)
	testing.expect(t,step_switch(&s,view,&h,.Forward))
	newer := finish_switch(&s,view,.Commit)
	view.items[2].minimized = false
	_, late := switch_selection(&s,choice,view)
	request, valid := switch_selection(&s,newer,view)
	testing.expect(t,!late && valid && request.window == 9 && h.recent[0] == 10)
}

@(test)
switch_reset_rejects_replaced_scene_focus_or_input :: proc(t: ^testing.T) {
	view := single_display(1,2,10,[]Switch_Item{{id=10},{id=9}})
	h: Frame_History
	for changed in ([]Switch_Context{
		single_display(2,2,10,view.items),single_display(1,3,10,view.items),single_display(1,2,9,view.items),
		single_display(1,2,10,[]Switch_Item{{id=9},{id=9}}),single_display(1,2,10,[]Switch_Item{{id=10},{id=99}}),
	}) {
		s: Window_Switch
		testing.expect(t,step_switch(&s,view,&h,.Forward))
		active := s
		choice := finish_switch(&s,view,.Commit)
		_, valid := switch_selection(&s,choice,changed)
		testing.expect(t,!valid && s.pending == {} && finish_switch(&active,changed,.Commit) == {})
	}
}

@(test)
switch_without_focus_and_wrap_at_capacity :: proc(t: ^testing.T) {
	s: Window_Switch
	h: Frame_History
	items: [len(s.order)+1]Switch_Item
	for &item, i in items { item.id = Window_Id(i+1) }
	view := single_display(1,1,0,items[:])
	testing.expect(t,!step_switch(&s,view,&h,.Forward))
	view.items = items[:len(s.order)]
	testing.expect(t,step_switch(&s,view,&h,.Backward) && switch_highlight(&s,view).id == Window_Id(len(s.order)))
	testing.expect(t,step_switch(&s,view,&h,.Forward) && switch_highlight(&s,view).id == 1)
	testing.expect(t,finish_switch(&s,view,.Cancel) == {} && s.pending == {})
	view.focused = 1
	view.items = items[:1]
	testing.expect(t,step_switch(&s,view,&h,.Forward) && finish_switch(&s,view,.Commit) == {})
}

@(test)
switch_cancels_game_capture_without_rearming_on_escape :: proc(t: ^testing.T) {
	box: Event_Inbox
	p := arm_test_pointer(t,&box,true)
	binding := p.binding
	boundary_press(&p,&box,binding,1,{window=1,mapping=3},1,true)
	testing.expect(t,p.phase == .Captured)
	view := single_display(1,1,1,[]Switch_Item{{id=1},{id=2}})
	s: Window_Switch
	h: Frame_History
	testing.expect(t,step_switch(&s,view,&h,.Forward,&p,&box))
	testing.expect(t,p.phase == .Suspended && box.queues[.Keys].active && !box.queues[.Pointer].active)
	testing.expect(t,finish_switch(&s,view,.Cancel) == {} && !relative_motion_allowed(&p,&box,binding,1))
}

@(test)
switch_chord_consumes_repeats_and_escape_drains_until_release :: proc(t: ^testing.T) {
	keys: Keymap
	gesture: Switch_Keys
	for e in ([]struct{ key: protocol.Key, expected: Switch_Action }{
		{{100,1},.Pass},{{15,1},.Pass},{{15,0},.Pass},{{100,0},.Pass},
		{{56,1},.Pass},{{15,1},.Forward},{{15,1},.Consume},{{15,2},.Consume},
		{{15,0},.Consume},{{54,1},.Consume},{{15,1},.Backward},{{15,0},.Consume},
		{{54,0},.Consume},{{1,1},.Cancel},{{1,0},.Consume},{{15,1},.Consume},
		{{15,0},.Consume},{{56,0},.Consume},{{56,1},.Pass},{{15,1},.Forward},{{56,0},.Commit},
	}) {
		testing.expect(t,switch_chord(&gesture,&keys,e.key) == e.expected)
		translate(&keys,e.key)
	}
	testing.expect(t,gesture == {})
}

@(test)
routing_switch_only_emits_a_final_change_and_resets_with_reader :: proc(t: ^testing.T) {
	s: Input_Service
	testing.expect(t,bind_input(&s,4,true))
	translate(&s.keys,{56,1})
	s.repeating, s.due = 23,300
	testing.expect(t,routing_switch_key(&s,{15,1}) && s.due == 0 && s.action == .None)
	testing.expect(t,routing_switch_key(&s,{15,0}) && routing_switch_key(&s,{30,1}) && s.count == 0)
	testing.expect(t,refresh_target(&s,5) && s.switch_keys == {} && !s.switch_other)
	testing.expect(t,!routing_switch_key(&s,{56,0}) && s.action == .None)
	translate(&s.keys,{56,1})
	testing.expect(t,routing_switch_key(&s,{15,1}) && routing_switch_key(&s,{56,0}))
	testing.expect(t,!s.active && next_shortcut(&s) == .Toggle_Focus && next_shortcut(&s) == .None)
}
