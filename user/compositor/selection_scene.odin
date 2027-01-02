#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// One open proposal can outlive the nested Save As for the old draft.
// All fields belong to this one window and scene. A takeover cancels
// unfinished work. The provider's current access is tracked separately.
Selections :: struct {
	last: u64,
	open,save: protocol.Selection_Result,
	creator,future: int,
	taken: bool,
}

when abi.OFFLINE_KIT {
	active_choice :: proc "contextless" () -> ^protocol.Selection_Result {
		s := &scene_app.selections
		for r in ([]^protocol.Selection_Result{&s.open,&s.save}) {
			if r.state == .Requested || r.state == .Picking { return r }
		}
		return nil
	}

	drop_creator :: proc "contextless" () {
		s := &scene_app.selections
		drop_grant(&s.creator)
		drop_grant(&s.future)
		s.taken = false
	}

	write_result :: proc "contextless" (r: ^protocol.Selection_Result) {
		m := rt.message()
		m^ = {length=size_of(r^)}
		copy(m.bytes[:],(cast(^[size_of(r^)]u8)r)[:])
	}

	cancel_dialog :: proc "contextless" (r: ^protocol.Selection_Result,rc: int) {
		if r.kind == .Save_As { drop_creator() }
		if r.kind == .Open && r.state == .Ready {
			dispose_offer()
			require(rt.set_ready(SOURCE,true) == 0)
		}
		r.state,r.status = .Failed,i32(rc)
		notify_client()
	}

	choose_call :: proc "contextless" (c: protocol.Window_Call) -> int {
		a := &scene_app
		e,s := &a.event,&a.selections
		if !a.guarded || !protocol.window_access(a.identity.requested,0) { return abi.DENIED }
		if c.action == .Choose_Clear {
			if c.sequence != e.document || active_choice() != nil || a.offered > 0 || s.creator > 0 { return abi.BUSY }
			drop_grant(&a.grant)
			a.file = {}
			require(rt.set_ready(SOURCE,true) == 0)
			return 0
		}
		if c.action == .Choose_Open || c.action == .Choose_Save_As {
			if c.sequence != protocol.SELECTION_API || s.last == u64(max(int)) { return abi.INVALID }
			save := c.action == .Choose_Save_As
			if save && !protocol.window_access(a.identity.requested,1) { return abi.DENIED }
			if e.active == 0 || a.lost || active_choice() != nil || s.creator > 0 ||
			   !save && (a.offered > 0 || e.close != 0) { return abi.BUSY }
			r := &s.save if save else &s.open
			s.last += 1
			r^ = {version=protocol.SELECTION_API,state=.Requested,ticket=s.last,
			      kind=.Save_As if save else .Open,file={version=protocol.WINDOW_VERSION,instance=e.instance,epoch=e.epoch}}
			require(rt.set_ready(SOURCE,true) == 0)
			return int(r.ticket)
		}
		if c.action == .Choose_Name {
			if a.offered <= 0 || s.open.state != .Ready || c.sequence != s.open.file.serial { return abi.CANCELLED }
			write_result(&s.open)
			return 0
		}
		r := &s.open if c.sequence == s.open.ticket else &s.save
		if r.ticket != c.sequence || c.sequence == 0 { return abi.CANCELLED }
		if c.action == .Choose_Cancel {
			cancel_dialog(r,abi.CANCELLED)
			require(rt.set_ready(SOURCE,true) == 0)
			return 0
		}
		if r.state != .Ready && r.state != .Failed { return abi.WOULD_BLOCK }
		write_result(r)
		return 0
	}

	destination_pickup :: proc "contextless" (m: ^abi.Message) {
		q: protocol.Destination_Call
		copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:m.length])
		m^ = {}
		a := &scene_app
		s := &a.selections
		adopt := q.published != 0
		if q.instance != a.event.instance || q.epoch != a.event.epoch ||
		   q.ticket == 0 || s.save.ticket != q.ticket || s.save.state != .Ready ||
		   s.taken != adopt || adopt && q.published <= 5 || a.lost { rt.reply(abi.CANCELLED); return }
		h := rt.duplicate(s.future if adopt else s.creator)
		if h <= 0 { rt.reply(h); return }
		if !rt.ready(rt.wait_any([]int{h},0),h) { rt.close(h); rt.reply(fs.CONFLICT); return }
		if adopt {
			// The edit handle was bound at creation. The receipt object is
			// descriptive only. It cannot select another provider method.
			drop_grant(&a.grant)
			a.grant,s.future = s.future,0
			a.file = s.save.file
			a.file.object,a.file.revision = q.published,1
			drop_creator()
			s.save = {}
			require(rt.set_ready(SOURCE,true) == 0)
		} else { s.taken = true }
		rt.reply(0,h)
	}

	// Only the trusted controller can send a name. The scene validates
	// its request lifetime before forwarding any result to a requester.
	deliver_selection :: proc "contextless" (m: ^abi.Message,offers: int) -> int {
		r: protocol.Selection_Result
		copy((cast(^[size_of(r)]u8)&r)[:],m.bytes[:m.length])
		s,e := &scene_app.selections,&scene_app.event
		if r.version != protocol.SELECTION_API || r.file.instance != e.instance || e.instance == 0 ||
		   r.file.epoch != e.epoch || !protocol.window_access(scene_app.identity.requested,r.file.edit) { return abi.DENIED }
		active := active_choice()
		if r.ticket != 0 {
			if active == nil || r.ticket != active.ticket || active.kind != r.kind { return abi.CANCELLED }
			if r.status < 0 { cancel_dialog(active,int(r.status)); return 0 }
		} else if r.status < 0 {
			if active != nil && active.ticket == 0 && active.kind == .Open { s.open = {} }
			return 0
		} else if active != nil || r.kind != .Open { return abi.BUSY }
		if !fs.valid_name(string(r.name[:r.length])) || scene_app.lost { return abi.INVALID }
		if r.kind == .Open {
			if scene_app.offered > 0 || s.creator > 0 || offers != 0 { return abi.BUSY }
			r.state = .Picking
			s.open = r
			return 0
		}
		if r.kind != .Save_As || offers != 2 || s.creator > 0 || r.file.edit != 1 ||
		   r.file.object != fs.PROJECTS+1 || r.file.revision != 0 { return abi.DENIED }
		s.creator = rt.accept_endpoint()
		if s.creator <= 0 { return abi.NO_SPACE }
		s.future = rt.accept_endpoint()
		if s.future <= 0 || !rt.ready(rt.wait_any([]int{s.creator},0),s.creator) {
			drop_creator()
			return fs.CONFLICT
		}
		r.state = .Ready
		s.save = r
		notify_client()
		return 0
	}
}
