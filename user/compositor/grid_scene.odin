#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"
import term "os:terminal"

// Only the desktop has the layout method. Each successful commit returns
// a new hit-test grant. A rejected proposal leaves the old grant usable.
send_layout :: proc "contextless" (scene: int, areas: []protocol.Rect, takeover := false) -> int {
	m := rt.message()
	if len(areas) > (len(m.bytes)-2)/size_of(protocol.Rect) { return abi.INVALID }
	m^ = abi.Message{op=CONTROL, length=u64(2+len(areas)*size_of(protocol.Rect))}
	m.bytes[0] = 't' if takeover else 'l'
	m.bytes[1] = GRID_LAYOUT_VERSION
	for area, i in areas {
		packet := transmute([size_of(area)]u8)area
		copy(m.bytes[2+i*len(packet):], packet[:])
	}
	return rt.invoke(abi.SYS_CALL, scene, 0, abi.REPLY_HANDLE)
}

paint_grant :: proc "contextless" (scene, slot: int, window: ^Window_Id) -> int {
	request := [3]u8{'r', SELECTION_VERSION, u8(slot)}
	h := rt.request(scene, CONTROL, string(request[:]))
	if h > 0 {
		m := rt.message()
		require(m.length == size_of(Window_Id))
		copy((cast(^[size_of(Window_Id)]u8)window)[:], m.bytes[:m.length])
		require(window^ != 0)
	}
	return h
}

// A trusted failure panel has its own retained pixels in the vacated
// slot. It occludes a sibling but has no window grant or client caret.
when abi.OFFLINE_KIT { panel_target: ^Surface }

hint_tile :: proc "contextless" (screen: int, m: ^abi.Message) -> int {
	when abi.OFFLINE_KIT {
		if panel_target != nil {
			a := panel_target.area
			r, colors, ok := protocol.decode_rect(m, {a.width,a.height})
			if !ok || !paint(panel_target,r,colors) { return abi.INVALID }
			return 0
		}
	}
	rt.message()^ = m^
	rt.message().op = protocol.PRESENT
	return stage_tile(screen)
}

hint_line :: proc "contextless" (screen: int, area: protocol.Rect, offset: int,
                                text: string, background, ink: protocol.RGB) {
	t := term.Terminal{endpoint=screen, submit=hint_tile}
	for &color, i in t.ink {
		for &channel, c in color {
			base := int(background[c])
			channel = u8(base+(int(ink[c])-base)*i/255)
		}
	}
	x := int(area.x)+(int(area.width)-len(text)*term.CELL_W)/2
	y := int(area.y)+(int(area.height)-term.CELL_H)/2+offset
	for i in 0..<len(text) { term.glyph(&t, x+i*term.CELL_W, y, text[i]) }
	require(t.submit != nil)
}

// The last view leaves only this hint. Erase just what we drew. A full
// screen fill starts a replacement scene and discards its predecessor's cursor.
reopen_hint :: proc "contextless" (screen: int, extent: protocol.Extent, visible: bool) {
	area := reopen_area(extent)
	if visible {
		hint_line(screen, area, 0, REOPEN_LABEL, BACKGROUND, {234,234,234})
	} else {
		require(submit(screen, protocol.PRESENT, area, BACKGROUND) == 0)
	}
}

// SOURCE belongs to the desktop for this layout. Retire only this
// renderer. A trusted panel has no client pixels or hit-test target.
failed_panel :: proc "contextless" (screen, i: int, keyboard: ^Keyboard, surfaces: []Surface, frames: []Copy_Frame, lost: bool) -> int {
	if i < 0 || i >= len(surfaces) || surfaces[i].area == {} { return abi.INVALID }
	if keyboard.target == i+1 { return abi.BUSY }
	require(rt.revoke(PAINT+u64(i)) == 0)
	when abi.BULK { forget_paint(i) }
	area := surfaces[i].area
	when abi.OFFLINE_KIT { pixels := surfaces[i].pixels }
	require(retire_surface(&surfaces[i], &frames[i]))
	surfaces[i].area = area
	bg := protocol.RGB{14,21,32}
	accent := protocol.RGB{255,180,72}
	direct := true
	when abi.OFFLINE_KIT {
		if floating.factory > 0 {
			direct = false
			area.x,area.y = 0,0
			s := &surfaces[i]
			s.pixels = pixels
			require(paint(s,area,[]protocol.RGB{bg}))
			require(paint(s,{0,0,area.width,2},[]protocol.RGB{accent}))
			panel_target = s
			floating.dirty = true
		}
		defer panel_target = nil
	}
	if direct {
		require(submit(screen, protocol.PRESENT, area, bg) == 0)
		require(submit(screen, protocol.PRESENT, {area.x,area.y,area.width,2}, accent) == 0)
	}
	if lost {
		hint_line(screen, area, -52, "Terminal session ended", bg, accent)
		hint_line(screen, area, -8, "Unsaved changes may have been lost.", bg, {224,234,245})
		hint_line(screen, area, 52, "Ctrl+1 to start fresh" if i == 0 else "Ctrl+2 to start fresh", bg, {224,234,245})
		return 0
	}
	hint_line(screen, area, -52, "Terminal view unavailable", bg, accent)
	hint_line(screen, area, -8, "Your session is still running.", bg, {224,234,245})
	hint_line(screen, area, 52, "Ctrl+T to retry", bg, {224,234,245})
	return 0
}

grid_control :: proc "contextless" (m: ^abi.Message, windows: ^Grid_Windows, paint_slot: int, keyboard: ^Keyboard, screen: int, extent: protocol.Extent,
                                    storage: []protocol.RGB, surfaces: []Surface, frames: []Copy_Frame) -> int {
	if paint_slot >= 0 {
		i := paint_slot
		if i >= len(surfaces) || surfaces[i].area == {} { return abi.INVALID }
		if keyboard.target == i+1 { return abi.BUSY }
		when abi.OFFLINE_KIT {
			rebind := windows.ids[i] != 0
			home := floating.windows[i].home
		}
		if bind_window(windows, i) == 0 { return abi.NO_SPACE }
		cancel_selection(frames[i:i+1])
		require(rt.revoke(PAINT+u64(i)) == 0)
		when abi.BULK { forget_paint(i) }
		if frames[i].phase == .Writing { require(cancel_frame(&frames[i], frames[i].sequence)) }
		frames[i].published = 0 // A fresh grant must supply its own complete first frame.
		if surfaces[i].pixels == nil {
			front, staging := grid_images(storage, i)
			require(front != nil && (abi.BULK || staging != nil))
			surfaces[i].pixels = front
			frames[i].pending = Surface{surfaces[i].area, staging, false}
		}
		when abi.OFFLINE_KIT {
			if floating.factory > 0 && !bind_grid_size(i,windows.ids[i],surfaces,rebind,home) { return abi.CLOSED }
		}
		return rt.mint_endpoint(PAINT+u64(i))
	}
	areas, rc := decode_grid(m, extent)
	if rc != 0 { return rc }
	takeover := m.bytes[0] == 't'
	keep := false
	when abi.OFFLINE_KIT {
		// Only withdrawing a background window may retain live focus.
		if !takeover && floating.factory > 0 && keyboard.target != 0 {
			i := keyboard.target-1
			keep = i == CLIENT_INDEX || areas[i] != {} && areas[1-i] == {} && surfaces[1-i].area != {}
		}
		if takeover && floating.factory > 0 {
			withdraw_file()
			strip.recovery = strip.shown
			strip.shown,strip.highlight = {},0
		}
	}
	if !takeover && keyboard.target != 0 && !keep { return abi.BUSY }
	if !keep {
		cancel_selection(frames)
		require(change_focus(keyboard, surfaces, 0))
	}
	require(rt.revoke(SOURCE) == 0)
	source := rt.mint_endpoint(SOURCE)
	require(source > 0)

	// No Present can interleave with this operation. Retire old grants
	// before recycling either backing image. A moving sibling retains
	// its PAINT grant, front buffer and any in-progress write.
	empty := true
	for &front, i in surfaces {
		if front.area == {} { continue }
		empty = false
		when abi.OFFLINE_KIT {
			if floating.factory > 0 && !takeover && areas[i] != {} && front.visible {
				if keep || floating.windows[i].parked || floating.windows[i].normal != {} || front.area != floating.windows[i].home || front.area.width != WIDTH || front.area.height != HEIGHT {
					areas[i] = front.area
				}
			}
		}
		if !takeover && front.area == areas[i] { continue }
		// A full composition must reveal the sibling in the same switch.
		// Only the small grid or a layout without a survivor needs erasure.
		clear := true
		when abi.OFFLINE_KIT {
			if floating.factory > 0 && !takeover {
				if scene_app.event.presented != 0 { clear,floating.dirty = false,true }
				for s,j in surfaces {
					if s.visible && areas[j] != {} { clear = false; floating.dirty = true }
				}
			}
		}
		if clear { require(submit(screen, protocol.PRESENT, front.area, BACKGROUND) == 0) }
		if takeover || areas[i] == {} {
			when abi.OFFLINE_KIT {
				if !takeover {
					if strip.highlight == windows.ids[i] { strip.highlight = 0 }
					forget_task(&strip.history,i)
					strip.recovery.frames[i] = {}
				}
			}
			windows.ids[i] = 0
			require(rt.revoke(PAINT+u64(i)) == 0)
			when abi.BULK { forget_paint(i) }
			require(retire_surface(&front, &frames[i]))
		}
	}
	client_visible := false
	when abi.OFFLINE_KIT { client_visible = scene_app.event.presented != 0 }
	if empty && !takeover && areas != {} && !client_visible { reopen_hint(screen, extent, visible=false) }
	for area, i in areas {
		if area == {} || surfaces[i].area == area { continue }
		if surfaces[i].area == {} {
			front, staging := grid_images(storage, i)
			require(front != nil && (abi.BULK || staging != nil))
			surfaces[i] = Surface{area, front, false}
			frames[i].pending = Surface{area, staging, false}
		} else {
			surfaces[i].area, frames[i].pending.area = area, area
			when abi.OFFLINE_KIT {
				if floating.factory > 0 {
					floating.windows[i].home = area
					g := &floating.windows[i].geometry
					g.confirmed,g.desired = inner_grid(area),inner_grid(area)
					floating.dirty = floating.dirty || surfaces[i].visible
					continue
				}
			}
			when ROUTING_TEST {
				compose_region(screen, surfaces, area, BACKGROUND, display_tile)
			} else {
				full := Damage{count=1}
				full.rects[0] = {0,0,area.width,area.height}
				submit_body(screen, i, &surfaces[i], &full)
				draw_indicator(screen, i, &surfaces[i], frames[i].caret, indicators[i], true)
			}
		}
	}
	when abi.OFFLINE_KIT {
		if floating.factory > 0 && !client_visible && (areas == {} || takeover) {
			h :: TASK_BAR_HEIGHT+term.CELL_H
			r := protocol.Rect{0,extent[1]-h,extent[0],h}
			require(submit(screen,protocol.PRESENT,r,BACKGROUND) == 0)
			strip.shown = {}
			send_tasks()
			if areas == {} { strip = {}; floating.dirty = true }
		}
	}
	if areas == {} && !client_visible { reopen_hint(screen, extent, visible=true) }
	return source
}
