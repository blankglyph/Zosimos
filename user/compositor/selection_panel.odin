#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import sel "os:selection"
import term "os:terminal"

when abi.OFFLINE_KIT {
	display_choice :: proc "contextless" (line: []protocol.RGB,q: ^Panel_Request,ink: protocol.RGB) {
		width :: 2*TASK_CELLS
		buf: sel.Label
		f := &panel.field
		caret := f.at if q.mode == .Leaf else -1
		name,pos := sel.label(&buf,&f.name,caret)
		n := int(q.length)
		title := string(q.text[:n])
		if q.mode == .Leaf {
			if f.error == .Overflow { title = "255 bytes max. Fix: " }
			if f.error == .Invalid { title = "Invalid name. Fix: " }
			n = len(title)
			task_text(line,0,title,ink)
			// Reserve the final cells for a visible, keyboard accessible
			// Browse action. Only the field scrolls, never the prefix.
			cells := width-13-n
			panel.offset = max(0,pos-cells+1)
			task_text(line,n,name[panel.offset:min(len(name),panel.offset+cells)],{104,221,207})
			task_text(line,width-12,"[Tab Browse]",ink)
			return
		}
		// Identical-looking pages must still have distinct confirmed
		// positions. Keep Enter for the final grant, not intermediate pages.
		cells := width-n
		if q.mode == .Browse {
			number := int(q.row)+1
			q.text[0],q.text[1],q.text[2] = u8('0'+number/100),u8('0'+number/10%10),u8('0'+number%10)
		}
		if panel.offset+cells < len(name) && q.mode == .Confirm_File {
			i,total := 1+panel.offset/cells,1+(len(name)-1)/cells
			prefix := [5]u8{u8('0'+i/10),u8('0'+i%10),'/',u8('0'+total/10),u8('0'+total%10)}
			task_text(line,0,string(prefix[:]),ink)
			task_text(line,5,title[5:],ink)
		} else { task_text(line,0,title,ink) }
		if q.mode == .Browse && panel.offset == 0 && len(name) > cells {
			hint: [width]u8
			task_text(line,n,sel.compact(hint[:cells],&f.name),ink)
			return
		}
		end := min(len(name),panel.offset+width-n)
		task_text(line,n,name[panel.offset:end],ink)
	}

	rearm_choice :: proc "contextless" () {
		if panel.sequence == max(u64) { panel.result.action = .Cancel; return }
		panel.sequence += 1
		panel.armed,floating.dirty = false,true
		_ = apply_focus(0)
	}

	choice_key :: proc "contextless" (key: u8) {
		q,v,f := &panel.request,&panel.result,&panel.field
		if q.mode == .Leaf {
			if key == protocol.KEY_TAB || key == 13 && sel.submit(f) {
				v.overflow = f.error == .Overflow
				v.action = .Browse if key == protocol.KEY_TAB else .Pick
				v.length,v.input = f.name.count,f.name.bytes
			} else if key != 13 { sel.edit(f,key) }
			floating.dirty = true
			return
		}
		if q.mode == .Browse {
			if key == protocol.KEY_UP { v.action = .Previous; return }
			if key == protocol.KEY_DOWN { v.action = .Next; return }
			if key == protocol.KEY_TAB { v.action = .Back; return }
			if key == 'f' || key == 'F' { v.action = .Fill; return }
			if key == 13 { v.action = .Choose; return }
		}
		buf: sel.Label
		name,_ := sel.label(&buf,&f.name)
		width := 2*TASK_CELLS-int(q.length)
		before := panel.offset
		if key == 13 {
			if panel.offset+width >= len(name) { v.action = .Grant; return }
		}
		sel.review_key(&panel.offset,width,len(name),6 if key == 13 else key)
		if before != panel.offset { rearm_choice() }
	}
}

when abi.OFFLINE_KIT {
	panel_points :: proc "contextless" (area: protocol.Rect,q: ^Point_Question,a: ^Point_Answer,receipt: Point_Receipt) {
		if !panel.armed || q.reset != 0 || receipt.cancelled { panel.pressed = 0; return }
		for r,i in a.results[:a.count] {
			if q.escapes & (u32(1)<<uint(i)) != 0 { panel.pressed = 0 }
			event := q.samples[i].change
			if event.kind != 1 || event.code != protocol.POINTER_LEFT { continue }
			was := panel.pressed
			panel.pressed = 0
			if !panel.armed || receipt.panel & (u8(1)<<uint(i)) == 0 || !point_in(r.pixel,area) { continue }
			col := (r.pixel[0]-area.x)/term.CELL_W
			key: u8
			#partial switch panel.request.mode {
			case .Mode:
				if col >= 12 && col < 18 { key = 'r' }
				if col >= 21 && col < 27 { key = 'e' }
				if col >= 30 { key = protocol.KEY_ESCAPE }
			case .Leaf:
				if col >= 44 { key = protocol.KEY_TAB }
			case .Browse:
				if col >= 4 && col < 7 { key = protocol.KEY_UP }
				if col >= 7 && col < 9 { key = protocol.KEY_DOWN }
				if col >= 10 { key = 13 }
				if col == 16 { key = 'f' }
			case .Confirm_File:
				if col < 5 { key = 13 }
			}
			if event.value == 1 { panel.pressed = key }
			else if key != 0 && was == key { panel_key(key); return }
		}
	}
}
