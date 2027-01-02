#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

// The scene and the controller have a private, session-bound route.
// Forward only the approved bytes and exact request, never browse state.
when abi.OFFLINE_KIT {
	report_choice :: proc "contextless" (d: ^Grid_Desktop, rc: int) -> int {
		p := &d.app.file
		if p.ticket == 0 && rc != 0 && p.pending <= 0 { p.create = false; return 0 }
		q := protocol.Selection_Result{version=protocol.SELECTION_API,ticket=p.ticket,file=p.choice,status=i32(rc),
		                               kind=.Save_As if p.create else .Open}
		if rc < 0 {
			q.file = {version=protocol.WINDOW_VERSION,instance=d.app.state.id,epoch=d.app.state.scene}
		} else { q.length,q.name = p.leaf.count,p.leaf.bytes }
		m := rt.message()
		m^ = {op=SOURCE,length=size_of(q)}
		copy(m.bytes[:],(cast(^[size_of(q)]u8)&q)[:])
		n := 0
		if rc == 0 && p.create {
			rt.handle_list()[0],rt.handle_list()[1] = u64(p.pending),u64(p.future)
			n = 2
		}
		status := rt.invoke(abi.SYS_CALL,d.source,n)
		if status == 0 && p.create || rc != 0 { p.ticket,p.create = 0,false }
		return status
	}

	end_choice :: proc "contextless" (d: ^Grid_Desktop, restore: bool) {
		p := &d.app.file
		return_to_app := restore && (p.ticket != 0 || p.restore)
		report_choice(d,abi.CANCELLED)
		cancel_choice(p)
		if return_to_app { select_app(d,false) }
	}

	requested_choice :: proc "contextless" (d: ^Grid_Desktop) {
		a := &d.app
		p := &a.file
		if !a.shown || a.id == 0 || p.issuer <= 0 { return }
		if send_client(d,.Inquiry) != 0 {
			if p.ticket != 0 { end_choice(d,true) }
			return
		}
		m := rt.message()
		q: protocol.Selection_Result
		if m.length != size_of(q) { return }
		copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:m.length])
		if q.state != .Requested || q.ticket == 0 || q.file.instance != a.state.id || q.file.epoch != a.state.scene { return }
		if p.worker > 0 || p.ticket != 0 || a.panel || !a.active {
			previous,create := p.ticket,p.create
			p.ticket,p.create = q.ticket,q.kind == .Save_As
			report_choice(d,abi.BUSY)
			p.ticket,p.create = previous,create
			return
		}
		p.ticket,p.create = q.ticket,q.kind == .Save_As
		if p.create {
			p.edit = 1
			if rc := start_choice(d); rc != 0 { choice_failure(d,rc) }
		} else { desktop_panel(d,.Mode,"@projects   R read   E edit   Esc cancel") }
	}
}
