package compositor

import "os:protocol"

// The controller supplies eligible lifetimes in a chosen scope. Neither
// grouping, application names, pixels nor layout membership are required.
Switch_Item :: struct {
	id: Window_Id,
	minimized: bool,
	workspace: u32,
	display: u64,
}

Switch_Context :: struct {
	scene, input: u64,
	focused: Window_Id,
	items: []Switch_Item,
	filter: Switch_Filter,
}

Window_Switch :: struct {
	scene, input: u64,
	origin: Window_Id,
	filter: Switch_Filter,
	order: [len(Layout{}.windows)]Window_Id,
	hidden: [len(Layout{}.windows)]u32, // Workspace eligible for explicit reveal.
	count, cursor: int,
	serial: u64,
	pending: Switch_Choice,
}

Switch_Action :: enum { Pass, Consume, Forward, Backward, Cancel, Commit }

// Pre-translation recognizer. Reserve right Alt for AltGr. Only a fresh
// Tab press advances. After Escape, drain the chord through Alt release.
Switch_Keys :: struct {
	held, cancelled: bool,
}

switch_chord :: proc "contextless" (keys: ^Switch_Keys, map_state: ^Keymap, key: protocol.Key) -> Switch_Action {
	k := &map_state.held
	if keys.held && key.code == 56 && key.value == 0 {
		cancelled := keys.cancelled
		keys^ = {}
		return .Consume if cancelled else .Commit
	}
	if keys.cancelled { return .Consume }
	fresh := key.value == 1 && key.code < len(k) && !k[key.code]
	if key.code == 15 && fresh && k[56] && !k[100] && !k[29] && !k[97] && !k[125] && !k[126] {
		keys.held = true
		return .Backward if k[42] || k[54] else .Forward
	}
	if !keys.held { return .Pass }
	if key.code == 1 && fresh {
		keys.cancelled = true
		return .Cancel
	}
	return .Consume
}

@(private)
switch_item :: proc "contextless" (items: []Switch_Item, id: Window_Id) -> Switch_Item {
	for item in items { if item.id == id { return item } }
	return {}
}

@(private)
valid_switch_context :: proc "contextless" (view: Switch_Context) -> bool {
	if view.filter.scope > .Session || view.scene == 0 || view.input == 0 || len(view.items) > len(Window_Switch{}.order) { return false }
	for item, i in view.items {
		if item.id == 0 || item.workspace == 0 || item.display == 0 && view.filter.scope != .Session ||
		   view.filter.scope == .Focused && item.workspace != view.filter.workspace ||
		   switch_item(view.items[:i],item.id) != {} { return false }
	}
	return true
}

// Freeze only the order. Remove lost candidates in place, retaining the
// cursor's hole so release cannot silently select its new occupant.
@(private)
refresh_switch :: proc "contextless" (s: ^Window_Switch, view: Switch_Context) -> bool {
	if s.scene == 0 { return false }
	if view.scene != s.scene || view.input != s.input ||
	   view.focused != s.origin || view.filter != s.filter || !valid_switch_context(view) {
		s^ = {serial=s.serial}
		return false
	}
	for &id, i in s.order[:s.count] {
		item := switch_item(view.items,id)
		// A display loss must not turn a highlighted visible window
		// into a surprise workspace switch, even in session scope.
		if item.id == 0 || item.display == 0 && item.workspace != s.hidden[i] { id = 0 }
		if item.display != 0 { s.hidden[i] = 0 }
	}
	return true
}

@(private)
append_candidate :: proc "contextless" (s: ^Window_Switch, view: Switch_Context, id: Window_Id) {
	item := switch_item(view.items,id)
	if item.id == 0 { return }
	for entry in s.order[:s.count] { if entry == id { return } }
	s.order[s.count] = id
	if item.display == 0 { s.hidden[s.count] = item.workspace }
	s.count += 1
}

// History is read once per gesture. The unactivated tail follows the
// controller's stable enumeration. A later reorder cannot redirect a tap.
step_switch :: proc "contextless" (s: ^Window_Switch, view: Switch_Context, history: ^Frame_History,
                                    action: Switch_Action, pointer: ^Pointer_Boundary = nil,
                                    inbox: ^Event_Inbox = nil) -> bool {
	if action != .Forward && action != .Backward { return false }
	if s.scene == 0 {
		s.pending = {}
		if !valid_switch_context(view) || s.serial == max(u64) { return false }
		if pointer != nil && pointer.phase == .Captured {
			if inbox == nil { return false }
			interrupt_pointer(pointer,inbox,.Grab)
		}
		s^ = {scene=view.scene,input=view.input,origin=view.focused,filter=view.filter,serial=s.serial+1}
		append_candidate(s,view,view.focused)
		have_origin := s.count != 0
		if history.generation == view.scene {
			for id in history.recent {
				if id == 0 { break }
				append_candidate(s,view,id)
			}
		}
		for item in view.items { append_candidate(s,view,item.id) }
		if !have_origin && action == .Forward { s.cursor = -1 }
	} else if !refresh_switch(s,view) { return false }
	for _ in 0..<s.count {
		s.cursor = (s.cursor+1)%s.count if action == .Forward else (s.cursor+s.count-1)%s.count
		if s.order[s.cursor] != 0 { return true }
	}
	s^ = {serial=s.serial}
	return false
}

// An overlay can ask for a highlight at a later presentation opportunity.
// A quick switch never waits for the overlay, a thumbnail or a redraw.
switch_highlight :: proc "contextless" (s: ^Window_Switch, view: Switch_Context) -> Switch_Item {
	if !refresh_switch(s,view) { return {} }
	return switch_item(view.items,s.order[s.cursor])
}

Switch_Choice :: struct {
	scene, input, serial: u64,
	origin: Window_Id,
	filter: Switch_Filter,
	item: Switch_Item,
	reveal: u32, // A commit may request a workspace change. Highlight never does.
}

// A minimized result requests restoration first. Do not activate or
// alter history while cycling. Only a deliberate release yields a choice.
finish_switch :: proc "contextless" (s: ^Window_Switch, view: Switch_Context, action: Switch_Action) -> Switch_Choice {
	item: Switch_Item
	if action == .Commit { item = switch_highlight(s,view) }
	choice: Switch_Choice
	if item.id != 0 && item.id != s.origin {
		choice = {s.scene,s.input,s.serial,s.origin,s.filter,item,0}
		if item.display == 0 { choice.reveal = item.workspace }
	}
	s^ = {serial=s.serial,pending=choice}
	return choice
}

@(private)
pending_switch_item :: proc "contextless" (s: ^Window_Switch, choice: Switch_Choice, view: Switch_Context) -> Switch_Item {
	if choice == {} || choice != s.pending { return {} }
	if !valid_switch_context(view) || choice.scene != view.scene || choice.input != view.input ||
	   choice.origin != view.focused || choice.filter != view.filter || choice.item.id == view.focused {
		s.pending = {}
		return {}
	}
	item := switch_item(view.items,choice.item.id)
	// Only a committed hidden choice may request a reveal. Wait for
	// confirmation of that workspace and any required restore, in either
	// order. A visible target disappearing cannot trigger a new reveal.
	if item.id == 0 || choice.reveal != 0 && choice.reveal != item.workspace ||
	   item.display == 0 && choice.reveal == 0 || item.minimized && !choice.item.minimized {
		s.pending = {}
		return {}
	}
	return item
}

// Check before requesting a restore and again before submitting the
// result. A cancelled or superseded gesture cannot reveal a hidden tile.
switch_restores_tile :: proc "contextless" (s: ^Window_Switch, choice: Switch_Choice, view: Switch_Context,
                                          ws: ^Mode_Workspace, w: ^Window_Lifetime) -> bool {
	item := pending_switch_item(s,choice,view)
	return item.minimized && item.display != 0 && item.display == ws.output && item.workspace == ws.id &&
	       view.scene == ws.scene && ws.visibility == .Visible && w.key.window == item.id && hidden_tile(ws,w) >= 0
}

// Recheck after any asynchronous restore. A later gesture supersedes a
// pending choice even if it picks the very same window. The existing
// selection path checks the live source grant and waits for confirmed focus.
switch_selection :: proc "contextless" (s: ^Window_Switch, choice: Switch_Choice, view: Switch_Context,
                                         workspace: ^Mode_Workspace = nil) -> (Selection, bool) {
	item := pending_switch_item(s,choice,view)
	if item.display == 0 || item.minimized { return {},false }
	// The fixed routing fixture has no dynamic layout. A tiled workspace
	// must first confirm the chosen pane, even after an earlier submission.
	if workspace != nil {
		ws := workspace
		if ws.scene != view.scene || ws.id != item.workspace || ws.output != item.display ||
		   ws.visibility == .Hidden {
			s.pending = {}
			return {},false
		}
		live := false
		for m in ws.members[:ws.count] {
			if m.window == item.id && !m.minimized { live = true; break }
		}
		if !live { s.pending = {}; return {},false }
		if ws.applied == .Tiling && ws.visibility == .Visible && eligible_tile(ws,item.id) {
			select_tile(ws,item.workspace,item.id)
			if ws.ticket != {} || ws.tiled_settings != ws.settings ||
			   ws.only != 0 && ws.only != item.id { return {},false }
		}
	}
	s.pending = {}
	return {version=SELECTION_VERSION,kind=.Window,window=item.id},true
}
