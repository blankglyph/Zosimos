package compositor

// Simulated workspace confirmations against two live routing identities.
// Do not move the guest windows, reveal anything or grant keyboard input.
probe_switch_scope :: proc "contextless" (game, notes: Window_Id) -> bool {
	primary := []Mode_Member{{window=game}}
	secondary := []Mode_Member{{window=notes}}
	spaces := [2]Switch_Workspace{{1,10,7,primary},{1,20,8,secondary}}
	desktop := Switch_Desktop{1,4,game,10,spaces[:]}
	s: Window_Switch
	buffer: Switch_Buffer
	history: Frame_History
	view, ok := switch_view(&buffer,desktop)
	if !ok || !step_switch(&s,view,&history,.Forward) ||
	   switch_highlight(&s,view).id != notes { return false }

	// The second monitor vanishes. Release cannot jump to its now-hidden
	// workspace. A separate explicit command may request that reveal.
	spaces[1].display = 0
	view, ok = switch_view(&buffer,desktop)
	if !ok || finish_switch(&s,view,.Commit) != {} { return false }
	view, ok = switch_view(&buffer,desktop,.Displayed,.All_Workspaces)
	if !ok || !step_switch(&s,view,&history,.Forward) { return false }
	choice := finish_switch(&s,view,.Commit)
	if choice.reveal != 20 || choice.item.id != notes { return false }
	if _, early := switch_selection(&s,choice,view); early { return false }

	spaces[0].display, spaces[1].display, desktop.workspace = 0,7,20
	view, ok = switch_view(&buffer,desktop,.Displayed,.All_Workspaces)
	request, valid := switch_selection(&s,choice,view)
	return ok && valid && request.kind == .Window && request.window == notes
}
