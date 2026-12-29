#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import term "os:terminal"
import rt "os:native"

when abi.OFFLINE_KIT {
	Window_Cue :: struct {
		window: Window_Id,
		mode: Window_Command,
		item: u8,
		refused: bool,
	}

	window_controls: struct {
		slot: int,
		held: Frame_Adjust,
		cue, flight, shown: Window_Cue,
		changed_at: u64,
	}

	refresh_controls :: proc "contextless" (i: int) {
		if output_queue.cues[i] == .Serial { output_queue.cues[i] = indicators[i] }
	}

	stop_adjustment :: proc "contextless" () {
		c := &window_controls
		if c.cue == {} { return }
		a := &c.held
		g := &floating.windows[c.slot].geometry
		if adjust_owns(a,g) { adjust_frame(a,a.target,g,.Cancel) }
		c.held,c.cue = {},{}
		refresh_controls(c.slot)
	}

	adjust_edges :: proc "contextless" (item: u8) -> bit_set[Frame_Edge] {
		switch item {
		case 1: return {.Left,.Bottom}
		case 2: return {.Left,.Top}
		case 3: return {.Right,.Top}
		}
		return {.Right,.Bottom}
	}

	apply_window_turn :: proc "contextless" (k: ^Keyboard, windows: ^Grid_Windows, turn: ^Window_Turn) {
		if turn.count > 0 && turn.count <= len(turn.commands) && turn.generation != 0 {
			cmd := turn.commands[0]
			if cmd == .Cancel || cmd == .Highlight { dismiss_start() }
			if cmd == .Start || cmd == .Shut_Down || cmd == .Dismiss_Start {
				for action in turn.commands[:turn.count] { start_action(action) }
				return
			}
			if cmd == .Highlight || cmd == .Cancel {
				if strip.highlight != turn.highlight {
					strip.highlight = turn.highlight
					if floating.factory > 0 { floating.dirty = true }
				}
				if cmd == .Highlight { stop_adjustment(); return }
			}
		}
		i := int(turn.slot)-1
		if i < 0 || i >= len(windows.ids) || k.target != i+1 || windows.ids[i] == 0 ||
		   turn.generation == 0 || int(turn.count) > len(turn.commands) { return }
		c := &window_controls
		g := &floating.windows[i].geometry
		id := windows.ids[i]
		target := Adjust_Target{1,turn.generation,g.generation,1,id}
		if c.cue.window != id || c.held.target != {} && c.held.target != target { stop_adjustment() }
		for cmd in turn.commands[:turn.count] {
			if cmd == .Cancel { stop_adjustment(); continue }
			if cmd == .Maximize || cmd == .Guide {
				stop_adjustment()
				if floating.factory > 0 {
					if cmd == .Guide { change_guide() }
					else { change_maximum(i) }
				}
				continue
			}
			if cmd == .Menu || cmd == .Move || cmd == .Resize {
				stop_adjustment()
				c.slot = i
				c.cue = {window=id,mode=cmd}
				if cmd != .Menu {
					if floating.factory > 0 && g.window == id && floating.windows[i].normal == {} && !floating.windows[i].toggle && live_drag.stream.input.drag.target == {} {
						prime_frame(i,g)
						action := Adjust_Action.Move if cmd == .Move else Adjust_Action.Resize
						c.cue.refused = !begin_frame_adjust(&c.held,target,action,&live_drag.workspace,&live_drag.scene,g)
					} else { c.cue.refused = true }
				}
			} else if c.cue.mode == .Menu {
				if cmd == .Left { c.cue.item = (c.cue.item+4)%5 }
				if cmd == .Right { c.cue.item = (c.cue.item+1)%5 }
			} else if cmd == .Commit {
				if adjust_owns(&c.held,g) { adjust_frame(&c.held,target,g,.Commit) }
				c.held,c.cue = {},{}
			} else if adjust_owns(&c.held,g) {
				if cmd == .Edge {
					c.cue.item = (c.cue.item+1)%4
					c.held.edges = adjust_edges(c.cue.item)
				} else if cmd >= .Left && cmd <= .Fine_Down {
					action := Adjust_Action(int(Adjust_Action.Left)+(int(cmd)-int(Window_Command.Left))%4)
					adjust_frame(&c.held,target,g,action,cmd >= .Fine_Left)
				}
			}
		}
		refresh_controls(i)
	}

	title_run :: proc "contextless" (t: ^term.Terminal, column, y: int, text: string) {
		term.title_text(t,term.TITLE_X+column*term.CELL_W,y,text)
	}

	// A refused step leaves the adjustment armed. Always draw its current
	// corner, including on a Tab that leaves the notice and geometry intact.
	resize_title :: proc "contextless" (t: ^term.Terminal, item: u8, notice: Resize_Notice, warning: string) {
		corners := [4]string{"Size SE","Size SW","Size NW","Size NE"}
		label := corners[item]
		hint := "   Tab edge  Enter Esc"
		if notice == .Capacity { hint = "  Too large  Arrows/Esc" }
		if notice == .Text { hint = "  Text will not fit  Esc" }
		y := term.TITLE_Y
		column := 0
		if warning != "" {
			title_run(t,0,y,warning)
			column = len(warning)+1
			label,hint = label[len("Size "):],""
			if notice == .Capacity { hint = " too large" }
			if notice == .Text { hint = " too small" }
		}
		if t.mode == .Retry_Shell && warning == "" {
			hint = "  Tab  Esc"
			if notice == .Capacity { hint = " too large" }
			if notice == .Text { hint = " text limit" }
		}
		title_run(t,column,y,label)
		title_run(t,column+len(label),y,hint)
	}

	// The same header coordinates are used for drawing and targeting.
	window_title :: proc "contextless" (i: int, title: string, t: ^term.Terminal) -> string {
		c := window_controls.cue
		if c.window == 0 || i != window_controls.slot || t.mode != .Focused && t.mode != .Retry_Shell { return title }
		// A recovery invitation can arm only after its actual words are
		// visible. Keep the keyboard command beside it, even on one pane.
		warning := scene_cue.state != .Normal && scene_cue.state != .Unavailable
		if c.mode == .Resize && !c.refused {
			resize_title(t,c.item,floating.windows[i].notice,title if warning else "")
			return ""
		}
		if warning || t.mode == .Retry_Shell {
			short := "Move"
			if c.mode == .Menu {
				choices := [5]string{">Move",">Size",">Open",">Other",">Close"}
				short = choices[c.item]
			} else if c.refused { short = "Fixed" }
			if !warning { return short }
			title_run(t,len(title)+2,term.TITLE_Y,short)
			return title
		}
		if c.refused { return "Cannot adjust  Esc to leave" }
		if c.mode == .Menu {
			term.fill(t,term.TITLE_X+int(c.item)*6*term.CELL_W,term.TITLE_Y+term.CELL_H+1,5*term.CELL_W,3,t.accent)
			return "Move  Size  Open  Other Close"
		}
		return "Move   Arrows  Enter OK  Esc"
	}

	controls_presented :: proc "contextless" () {
		c := &window_controls
		if c.shown != c.flight {
			c.shown,c.changed_at = c.flight,u64(rt.monotonic_ns())
		}
	}
}
