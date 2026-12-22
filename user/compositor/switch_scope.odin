package compositor

// The scope limits a trusted snapshot of one session. It never expands
// the controller's grants. A remappable command can override the preference
// for one gesture without changing the next ordinary switch.
Switch_Scope :: enum { Displayed, Focused, Session }
Switch_Command :: enum { Default, All_Workspaces }
Switch_Filter :: struct {
	scope: Switch_Scope,
	workspace: u32, // Only focused-workspace gestures pin a workspace.
}

Switch_Workspace :: struct {
	scene: u64,
	id: u32,
	display: u64, // Confirmed output lifetime. Zero for a hidden workspace.
	members: []Mode_Member,
}

Switch_Desktop :: struct {
	scene, input: u64,
	focused: Window_Id,
	workspace: u32,
	workspaces: []Switch_Workspace,
}

Switch_Buffer :: [len(Layout{}.windows)]Switch_Item

// Snapshot confirmed membership only. Fullscreen still counts as displayed
// even when the game occludes all other windows on that workspace.
switch_workspace :: proc "contextless" (ws: ^Mode_Workspace) -> Switch_Workspace {
	if ws.count < 0 || ws.count > len(ws.members) || ws.base == 0 ||
	   ws.visibility != .Hidden && ws.output == 0 { return {} }
	display := u64(0) if ws.visibility == .Hidden else ws.output
	return {ws.scene,ws.id,display,ws.members[:ws.count]}
}

@(private)
location_rank :: proc "contextless" (item: Switch_Item, current: u32) -> int {
	if item.display == 0 { return 0 }
	return 2 if item.workspace == current else 1
}

// Build once per confirmed membership change or gesture, never on pointer
// motion. A shared window has one entry, preferring the focused workspace,
// then another displayed location. Break equal ranks independently of order.
switch_view :: proc "contextless" (buffer: ^Switch_Buffer, desktop: Switch_Desktop,
                                  preference: Switch_Scope = .Displayed,
                                  command: Switch_Command = .Default) -> (Switch_Context, bool) {
	if desktop.scene == 0 || desktop.input == 0 || preference > .Session || command > .All_Workspaces ||
	   len(desktop.workspaces) > len(buffer) { return {},false }
	filter := Switch_Filter{scope=preference}
	if command == .All_Workspaces { filter.scope = .Session }
	if filter.scope == .Focused { filter.workspace = desktop.workspace }
	current := false
	unique: Switch_Buffer
	n := 0
	for ws, i in desktop.workspaces {
		if ws.scene != desktop.scene || ws.id == 0 || len(ws.members) > len(buffer) { return {},false }
		for prior in desktop.workspaces[:i] { if prior.id == ws.id { return {},false } }
		if ws.id == desktop.workspace && ws.display != 0 { current = true }
		for member, j in ws.members {
			if member.window == 0 { return {},false }
			for prior in ws.members[:j] { if prior.window == member.window { return {},false } }
			item := Switch_Item{member.window,member.minimized,ws.id,ws.display}
			slot := n
			for existing, k in unique[:n] {
				if existing.id == item.id { slot = k; break }
			}
			if slot == n {
				if n == len(buffer) { return {},false }
				n += 1
			} else {
				old := unique[slot]
				if old.minimized != item.minimized { return {},false }
				a, b := location_rank(item,desktop.workspace), location_rank(old,desktop.workspace)
				if a < b || a == b && item.workspace > old.workspace { continue }
			}
			unique[slot] = item
		}
	}
	if !current { return {},false }
	buffer^ = {}
	eligible := 0
	for item in unique[:n] {
		if filter.scope != .Session && item.display == 0 ||
		   filter.scope == .Focused && item.workspace != filter.workspace { continue }
		buffer[eligible] = item
		eligible += 1
	}
	return {desktop.scene,desktop.input,desktop.focused,buffer[:eligible],filter},true
}

// Update only on a confirmed activation or confirmed membership change.
// Hidden windows retain their positions even for a focused-only preference.
remember_desktop :: proc "contextless" (history: ^Frame_History, desktop: Switch_Desktop, activated: Window_Id) -> bool {
	all: Switch_Buffer
	view, ok := switch_view(&all,desktop,.Session)
	if !ok { return false }
	if activated != 0 {
		item := switch_item(view.items,activated)
		if desktop.focused != activated || item.display == 0 || item.minimized { return false }
	}
	live: [len(history.recent)]Window_Id
	for item, i in view.items { live[i] = item.id }
	remember_lifetimes(history,desktop.scene,activated,live[:len(view.items)])
	return true
}
