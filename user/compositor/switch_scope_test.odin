#+build !freestanding
package compositor

import "core:testing"

@(test)
scope_defaults_to_displayed_workspaces_and_deduplicates_by_lifetime :: proc(t: ^testing.T) {
	a, _ := setup_mode(t,1)
	a.visibility = .Fullscreen
	b := Mode_Workspace{scene=3,base=1,id=2,output=8,visibility=.Visible,count=3}
	b.members[0], b.members[1], b.members[2] = {window=10},{window=11,minimized=true},{window=12}
	c := Mode_Workspace{scene=3,base=1,id=3,output=8,visibility=.Hidden,count=2}
	c.members[0], c.members[1] = {window=12},{window=13}
	workspaces := [3]Switch_Workspace{switch_workspace(&c),switch_workspace(&b),switch_workspace(&a)}
	desktop := Switch_Desktop{3,1,10,1,workspaces[:]}
	buffer: Switch_Buffer
	view, ok := switch_view(&buffer,desktop)
	testing.expect(t,ok && len(view.items) == 4 && switch_item(view.items,13) == {})
	testing.expect(t,switch_item(view.items,10) == {10,false,1,7})
	testing.expect(t,switch_item(view.items,11) == {11,true,2,8})
	testing.expect(t,switch_item(view.items,12) == {12,false,2,8})
	view, ok = switch_view(&buffer,desktop,.Focused)
	testing.expect(t,ok && len(view.items) == 2 && switch_item(view.items,11) == {})
	view, ok = switch_view(&buffer,desktop,.Focused,.All_Workspaces)
	testing.expect(t,ok && len(view.items) == 5 && switch_item(view.items,13) == {13,false,3,0})
	view, ok = switch_view(&buffer,desktop,.Focused)
	testing.expect(t,ok && len(view.items) == 2 && buffer[2] == {})
	testing.expect(t,a.visibility == .Fullscreen && a.ticket == {} && b.members[1].minimized && c.visibility == .Hidden)
}

@(test)
scope_preserves_one_activation_order_even_while_hidden :: proc(t: ^testing.T) {
	spaces := [3]Switch_Workspace{
		{1,1,7,[]Mode_Member{{window=1},{window=2}}},
		{1,2,8,[]Mode_Member{{window=3}}},
		{1,3,9,[]Mode_Member{{window=4}}},
	}
	d := Switch_Desktop{1,2,3,2,spaces[:]}
	h: Frame_History
	testing.expect(t,remember_desktop(&h,d,3))
	d.focused, d.workspace = 4,3
	testing.expect(t,remember_desktop(&h,d,4))
	d.focused, d.workspace, spaces[2].display = 1,1,0
	testing.expect(t,remember_desktop(&h,d,1) && remember_desktop(&h,d,0))
	before := h
	testing.expect(t,!remember_desktop(&h,d,4) && h == before)
	expected := [3]Window_Id{3,2,4}
	for scope, i in ([3]Switch_Scope{.Displayed,.Focused,.Session}) {
		s: Window_Switch
		buffer: Switch_Buffer
		view, ok := switch_view(&buffer,d,scope)
		testing.expect(t,ok && step_switch(&s,view,&h,.Forward))
		item := switch_highlight(&s,view)
		testing.expect(t,item.id == expected[i] && h == before)
		testing.expect(t,finish_switch(&s,view,.Cancel) == {} && spaces[2].display == 0)
	}
}

@(test)
scope_commit_waits_for_reveal_and_restore_in_either_order :: proc(t: ^testing.T) {
	testing.expect(t,probe_switch_scope(1,2))
	for restore_first in ([2]bool{true,false}) {
		spaces := [2]Switch_Workspace{
			{1,1,7,[]Mode_Member{{window=1}}},{1,2,0,[]Mode_Member{{window=2,minimized=true}}},
		}
		d := Switch_Desktop{1,2,1,1,spaces[:]}
		buffer: Switch_Buffer
		h: Frame_History
		s: Window_Switch
		view, ok := switch_view(&buffer,d,.Displayed,.All_Workspaces)
		testing.expect(t,ok && step_switch(&s,view,&h,.Forward) && switch_highlight(&s,view).minimized)
		testing.expect(t,s.pending == {} && spaces[1].display == 0)
		choice := finish_switch(&s,view,.Commit)
		testing.expect(t,choice.reveal == 2 && choice.item.minimized)
		if restore_first { spaces[1].members[0].minimized = false } else { spaces[1].display = 9 }
		view, ok = switch_view(&buffer,d,.Session)
		_, early := switch_selection(&s,choice,view)
		testing.expect(t,ok && !early && s.pending == choice)
		spaces[1].display, spaces[1].members[0].minimized = 9,false
		view, ok = switch_view(&buffer,d,.Session)
		request, valid := switch_selection(&s,choice,view)
		testing.expect(t,ok && valid && request.window == 2 && s.pending == {})
	}
}

@(test)
scope_hotplug_keeps_only_a_surviving_displayed_lifetime :: proc(t: ^testing.T) {
	for scope in ([2]Switch_Scope{.Displayed,.Session}) {
		spaces := [2]Switch_Workspace{
			{1,1,7,[]Mode_Member{{window=1}}},{1,2,8,[]Mode_Member{{window=2}}},
		}
		d := Switch_Desktop{1,2,1,1,spaces[:]}
		buffer: Switch_Buffer
		h: Frame_History
		s: Window_Switch
		view, ok := switch_view(&buffer,d,scope)
		testing.expect(t,ok && step_switch(&s,view,&h,.Forward))
		lost, pending := s,s
		choice := finish_switch(&pending,view,.Commit)
		spaces[1].display = 0
		view, ok = switch_view(&buffer,d,scope)
		testing.expect(t,ok && finish_switch(&lost,view,.Commit) == {})
		_, selected := switch_selection(&pending,choice,view)
		testing.expect(t,!selected && pending.pending == {})
		// A single confirmed transition rehomes the same live window.
		spaces[0].members = []Mode_Member{{window=1},{window=2}}
		view, ok = switch_view(&buffer,d,scope)
		testing.expect(t,ok && switch_highlight(&s,view) == {2,false,1,7})
		choice = finish_switch(&s,view,.Commit)
		request, valid := switch_selection(&s,choice,view)
		testing.expect(t,valid && request.window == 2 && choice.reveal == 0)
	}
}

@(test)
scope_mixed_scenes_ambiguous_membership_and_overflow_fail_closed :: proc(t: ^testing.T) {
	spaces := [2]Switch_Workspace{
		{1,1,7,[]Mode_Member{{window=1}}},{1,2,8,[]Mode_Member{{window=2}}},
	}
	d := Switch_Desktop{1,2,1,1,spaces[:]}
	buffer: Switch_Buffer
	_, ok := switch_view(&buffer,d)
	testing.expect(t,ok)
	saved := buffer
	many: [len(buffer)]Mode_Member
	for &m,i in many { m.window = Window_Id(i+2) }
	for invalid in ([]Switch_Workspace{
		{2,2,8,[]Mode_Member{{window=2}}},{1,1,8,[]Mode_Member{{window=2}}},
		{1,2,8,[]Mode_Member{{window=1,minimized=true}}},{1,2,8,[]Mode_Member{{window=0}}},
		{1,2,8,[]Mode_Member{{window=2},{window=2}}},{1,2,8,many[:]},
	}) {
		spaces[1] = invalid
		_, valid := switch_view(&buffer,d)
		testing.expect(t,!valid && buffer == saved)
	}
}

@(test)
scope_change_and_reassigned_hidden_destination_cancel_the_choice :: proc(t: ^testing.T) {
	spaces := [2]Switch_Workspace{
		{1,1,7,[]Mode_Member{{window=1},{window=3}}},{1,2,0,[]Mode_Member{{window=2}}},
	}
	d := Switch_Desktop{1,2,1,1,spaces[:]}
	buffer: Switch_Buffer
	h: Frame_History
	s: Window_Switch
	view, ok := switch_view(&buffer,d)
	testing.expect(t,ok && step_switch(&s,view,&h,.Forward))
	view, ok = switch_view(&buffer,d,.Session)
	testing.expect(t,ok && finish_switch(&s,view,.Commit) == {})
	testing.expect(t,step_switch(&s,view,&h,.Backward))
	choice := finish_switch(&s,view,.Commit)
	testing.expect(t,choice.reveal == 2)
	spaces[1].id, spaces[1].display = 3,8
	view, ok = switch_view(&buffer,d,.Session)
	_, selected := switch_selection(&s,choice,view)
	testing.expect(t,ok && !selected && s.pending == {})
}
