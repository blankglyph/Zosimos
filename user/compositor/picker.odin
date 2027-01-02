#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"
import sel "os:selection"
import fs "os:storage"

when abi.OFFLINE_KIT {
	// Private to a supervised picker process. It has no window, device,
	// desktop or general collection handle. Every storage wait is guarded
	// by the controller's revocable dialog lifetime.
	Picker :: struct {
		life,root,cursor,document,future: int,
		list: fs.Listing,
		filter,row,target: sel.Name,
		index: int,
		info: fs.Header,
		create,edit: bool,
	}

	browse :: proc "contextless" (p: ^Picker, n: int, query: string) -> int {
		if n >= fs.LIST_LIMIT { return abi.INVALID }
		// Forward uses the live cursor. Backward uses a new bounded cursor
		// pinned to the same revision, never a silent refresh.
		old := p.list.revision
		if p.cursor <= 0 || n < p.index {
			if p.cursor > 0 { rt.close(p.cursor) }
			p.cursor = fs.list(p.root,query,guard=p.life)
			if p.cursor <= 0 { return p.cursor }
			p.list,p.index = {cursor=p.cursor,revision=old},-1
		}
		for p.index < n {
			key,dir,rc := fs.next_entry(&p.list,p.life)
			if rc != 0 { return rc }
			if dir { continue }
			if !sel.assign(&p.row,key) { return abi.INVALID }
			p.index += 1
		}
		return protocol.PICKER_ROW
	}

	picker_action :: proc "contextless" (p: ^Picker, q: ^protocol.Picker_Command) -> int {
		key := string(q.name[:q.length])
		m := rt.message()
		if q.action == .Authorize {
			if p.document <= 0 || key != sel.value(&p.target) { return abi.CANCELLED }
			if !rt.ready(rt.wait_any([]int{p.document},0),p.document) { return fs.CONFLICT }
			m^ = {}
			fs.encode(m,p.info)
			return p.document
		}
		if p.document > 0 { rt.close(p.document); p.document = 0 }
		if q.action == .Browse {
			if p.cursor <= 0 || key != sel.value(&p.filter) {
				if p.cursor > 0 { rt.close(p.cursor) }
				p.cursor,p.list,p.row,p.filter,p.index = 0,{},{},{},-1
				p.filter.count = u8(copy(p.filter.bytes[:],transmute([]u8)key))
			}
			n := int(q.row)
			rc := browse(p,n,key)
			if rc == abi.NOT_FOUND && p.index >= 0 { rc = protocol.PICKER_ROW }
			if rc == protocol.PICKER_ROW {
				response := protocol.Picker_Command{.Browse,u16(p.index),p.row.count,p.row.bytes}
				m^ = {length=size_of(response)}
				copy(m.bytes[:],(cast(^[size_of(response)]u8)&response)[:])
			}
			return rc
		}
		if !sel.assign(&p.target,key) { return abi.INVALID }
		h := fs.Header{action=.Prepare_Create if p.create else .Open,writable=u8(p.edit)}
		if q.action == .Select {
			if p.index != int(q.row) || p.list.revision == 0 || p.target != p.row { return fs.CONFLICT }
			h.revision = p.list.revision
		} else if q.action != .Resolve { return abi.INVALID }
		_,_,handle := fs.rpc(p.root,h,key,true,p.life)
		if handle <= 0 { return handle }
		info,_,ok := fs.decode(m)
		if !ok || info.action != h.action || info.durable != 1 || info.volume == 0 ||
		   info.directory != 0 || info.writable != h.writable ||
		   (info.id != fs.PROJECTS+1 || info.revision != 0 if p.create else info.id <= 5 || info.revision == 0) {
			rt.close(handle)
			return abi.INVALID
		}
		p.info = info
		if !p.create {
			p.document = handle
			return protocol.PICKER_REVIEW
		}
		defer rt.close(handle)
		// Only the trusted picker can split the private factory route.
		// Give the inactive post-save method to the controller first.
		_,_,p.future = fs.rpc(handle,{action=.View},handle=true,guard=p.life)
		if p.future <= 0 { return p.future }
		_,_,p.document = fs.rpc(handle,{action=.View,writable=1},handle=true,guard=p.life)
		if p.document <= 0 { return p.document }
		m^ = {}
		fs.encode(m,p.info)
		return p.future
	}

	picker_service :: proc "contextless" () -> ! {
		p := Picker{life=rt.handle("dialog"),root=rt.handle("new-file"),index=-1}
		p.create = p.root > 0
		if !p.create { p.root = rt.handle("edit") }
		p.edit = p.root > 0
		if !p.edit { p.root = rt.handle("read") }
		if p.root <= 0 || p.life <= 0 { rt.exit(1) }
		route := rt.mint_endpoint(protocol.PICKER_STEP,true)
		if route <= 0 || rt.request(p.life,protocol.PICKER_LIFE,"",route) != 0 { rt.exit(1) }
		rt.close(route)
		for {
			ev,rc := rt.wait_events([]int{abi.SELF,p.life,p.root})
			if rc != 0 || rt.is_closed(&ev,p.life) || rt.is_closed(&ev,p.root) { rt.exit(0) }
			m,n := rt.receive_offers(poll=true)
			if m == nil { continue }
			q: protocol.Picker_Command
			if n != 0 || m.op != protocol.PICKER_STEP || m.length != size_of(q) { rt.exit(1) }
			copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:m.length])
			result := picker_action(&p,&q)
			if result > 0 {
				// Move the checked endpoint. The published grant then has
				// no dependency on the lifetime of this process.
				if result == p.future {
					if rt.try_reply(0,result) != 0 { rt.exit(0) }
					p.future = 0
					continue
				}
				rt.reply(0,result)
				rt.exit(0)
			}
			if result != protocol.PICKER_REVIEW && result != protocol.PICKER_ROW { m^ = {} }
			if rt.try_reply(result) != 0 { rt.exit(0) }
		}
	}
}
