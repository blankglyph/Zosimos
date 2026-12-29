#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import rt "os:native"
import term "os:terminal"

when abi.OFFLINE_KIT {
	start_menu: struct {
		mode,flight,shown: Start_Mode,
		changed_at: u64,
		wait: int,
		reason: protocol.Shutdown_Error,
	}

	dismiss_start :: proc "contextless" () {
		if start_menu.mode == .Disabled || start_menu.mode == .Closed { return }
		start_menu.mode,floating.dirty = .Closed,true
	}

	confirm_start :: proc "contextless" () {
		if start_menu.shown != start_menu.flight {
			start_menu.shown,start_menu.changed_at = start_menu.flight,u64(rt.monotonic_ns())
		}
	}

	start_action :: proc "contextless" (cmd: Window_Command) {
		s := &start_menu
		if cmd == .Dismiss_Start { dismiss_start(); return }
		if floating.factory <= 0 || panel.request.mode != .None || s.mode != s.shown || s.flight != s.shown { return }
		if cmd == .Start && s.mode == .Closed {
			s.mode,floating.dirty = .Open,true
			if s.wait > 0 { s.mode = .Checking }
		} else if cmd == .Shut_Down && s.mode == .Open && s.wait == 0 {
			s.mode,floating.dirty = .Checking,true
			// Init returns a completion for a single fixed operation. Keep
			// servicing display and input while the shell checks storage.
			h := rt.request(rt.handle("shutdown"),protocol.MENU_SHUTDOWN,"")
			if h > 0 { s.wait = h }
			else {
				s.mode,s.reason = .Notice,.Failed
				if h == abi.NO_SPACE { s.reason = .Capacity }
			}
		}
	}

	finish_shutdown :: proc "contextless" () {
		s := &start_menu
		result,rc := rt.wait(s.wait)
		s.wait = 0
		// Success powers off the guest. A returned helper always means the
		// system stayed on. Never retry a failed operation automatically.
		if s.mode != .Checking { return }
		s.mode,s.reason,floating.dirty = .Notice,.Failed,true
		if rc == 0 && result.kind == .Exited && result.exit_code >= 0 &&
		   result.exit_code <= int(protocol.Shutdown_Error.Timeout) {
			s.reason = protocol.Shutdown_Error(result.exit_code)
		}
	}

	start_symbol :: proc "contextless" (pixels: []protocol.RGB, stride,x,y: int, rows: []string, ink: protocol.RGB) {
		for row,j in rows {
			for c,i in row {
				if c == '#' { pixels[(y+j)*stride+x+i] = ink }
			}
		}
	}

	stage_start :: proc "contextless" (guide_offset: int) {
		s := &start_menu
		s.flight = s.mode
		down := s.flight != .Closed
		metal := protocol.RGB{112,207,199}
		if down { metal = {88,178,173} }
		solid :: protocol.GRID_WINDOWS*protocol.GRID_CAPACITY
		button := task_line(start_button(floating.extent),solid+START_OFFSET,metal)
		bevel(button,START_SIDE,metal,down)
		// A 12 × 12 ring below the horns, with the cross on its axis.
		mark := []string{
			"##        ##",
			"##        ##",
			" ##      ## ",
			"  ##    ##  ",
			"   ######   ",
			"  ########  ",
			" ###    ### ",
			" ##      ## ",
			"##        ##",
			"##        ##",
			"##        ##",
			"##        ##",
			" ##      ## ",
			" ###    ### ",
			"  ########  ",
			"   ######   ",
			"     ##     ",
			"     ##     ",
			"  ########  ",
			"  ########  ",
			"     ##     ",
			"     ##     ",
			"     ##     ",
		}
		// Engraved strokes have a bright lower lip and a shadowed cut.
		x,y := (START_SIDE-len(mark[0]))/2,(START_SIDE-len(mark))/2
		if down { x += 1; y += 1 }
		start_symbol(button,START_SIDE,x+1,y+1,mark,{194,251,238})
		start_symbol(button,START_SIDE,x,y,mark,{11,46,55})
		if !down { return }
		area := start_popup(floating.extent,s.flight)
		paper,light := protocol.RGB{35,52,73},protocol.RGB{235,243,251}
		pixels := task_line(area,guide_offset,paper)
		width := int(area.width)
		if s.flight == .Open {
			start_symbol(pixels,width,22,15,[]string{
				"        ##        ","        ##        ","    ##  ##  ##    ",
				"   ##   ##   ##   ","  ##    ##    ##  "," ##     ##     ## ",
				" ##     ##     ## ","##      ##      ##","##              ##",
				"##              ##","##              ##"," ##            ## ",
				" ##            ## ","  ##          ##  ","   ##        ##   ",
				"    ###    ###    ","      ######      ",
			},{104,221,207})
			task_text(pixels[10*width:][:term.CELL_H*width],4,"Shut down",light)
		} else {
			line,detail := "Checking storage...", "Finishing shutdown"
			if s.flight == .Notice { line,detail = shutdown_notice(s.reason) }
			task_text(pixels[:term.CELL_H*width],1,line,{255,190,82})
			task_text(pixels[term.CELL_H*width:],1,detail,light)
		}
		for &p in pixels[:width*2] { p = {104,221,207} }
	}
}
