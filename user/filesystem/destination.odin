package filesystem

import "os:abi"
import rt "os:native"
import fs "os:storage"

// The picker alone receives a pending destination factory. A one-use
// creation method cannot write the published document. The scene keeps
// the edit method inaccessible until publication AND explicit adoption.
destination_part :: proc "contextless" (source: ^Binding,m: ^abi.Message,h: fs.Header,data: string) -> (int,int) {
	if h != (fs.Header{version=fs.VERSION,action=.View,writable=h.writable}) || data != "" ||
	   source.partner == max(u64) || (source.partner == 0) != (h.writable == 0) { return abi.DENIED,0 }
	if !selection_live(source) { return fs.CONFLICT,0 }
	if serial >= max(u64)-1 { return abi.NO_SPACE,0 }
	for &b in bindings {
		if b.root != 0 { continue }
		serial += 1
		root := rt.mint_endpoint(serial)
		if root <= 0 { return root,0 }
		offer := rt.duplicate(root)
		if offer <= 0 { rt.close(root); return offer,0 }
		b = {method=serial,root=root,role=.Awaiting,leaf=source.leaf,length=source.length}
		if source.partner == 0 {
			source.partner = serial
		} else {
			b.role,b.create,b.session,b.partner = .Selected,true,source.session,source.partner
			if rt.set_ready(b.method,true) != 0 {
				rt.close(offer)
				release_binding(&b)
				return abi.NO_SPACE,0
			}
			source.partner = max(u64)
		}
		m^ = {}
		return 0,offer
	}
	return abi.NO_SPACE,0
}

activate_destination :: proc "contextless" (source: ^Binding) {
	partner := binding_for(source.partner)
	if partner == nil || partner.role != .Awaiting { return }
	partner.role = .Selected
	partner.session = {kind=.Document,id=source.session.id,write=true,epoch=source.session.epoch}
	// Reuse the readiness place reserved by the one-shot method. The
	// creation receipt can still be checked via its original session.
	if rt.set_ready(source.method,false) != 0 || rt.set_ready(partner.method,true) != 0 { rt.exit(2) }
}
