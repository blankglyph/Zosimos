package init

import "os:abi"
import "os:protocol"
import fs "os:storage"
import rt "os:native"

when abi.OFFLINE_KIT {
	picker_method: u64

	configure_picker :: proc "contextless" (start: ^abi.Startup,child,lease: int) -> int {
		provider := root_provider(fs.PROJECTS)
		if provider <= 0 { return fs.OFFLINE }
		slot := protocol.add_grant(start,"dialog")
		if slot < 0 { return slot }
		if rc := rt.grant_copy(child,slot,lease); rc != 0 { return rc }
		label := "new-file" if picker_method == fs.PICK_CREATE else "edit" if picker_method == fs.PICK_EDIT else "read"
		slot = protocol.add_grant(start,label)
		if slot < 0 { return slot }
		return rt.grant_endpoint(child,slot,provider,picker_method,true)
	}

	// One visible dialog in this session. A proposal already delivered
	// to the scene needs neither a picker task nor another init route.
	start_picker :: proc "contextless" (q: protocol.Window_Choice) -> int {
		// Borrow only two temporary slots in this single dispatch. The
		// desktop owns the one-use wait, just as for its terminal views.
		if !secure_routes(2) { return protocol.NO_ROUTE }
		lease := rt.accept_endpoint(protocol.PICKER_LIFE,abi.REPLY_VALUE)
		if lease <= 0 { return protocol.NO_ROUTE if lease == abi.NO_SPACE else lease }
		picker_method = fs.PICK_CREATE if q.create != 0 else fs.PICK_EDIT if q.edit != 0 else fs.PICK_READ
		// Use ordinary free capacity. This role never takes a restart key.
		child := launch_role("grid","picker",.Picker,0,lease)
		rt.close(lease)
		// The ordinary factory reports NO_SPACE for both task slots and
		// backing. Preserve that stage before any file operation can run.
		if child == abi.NO_SPACE { return protocol.NO_CHILD }
		if child <= 0 { return child }
		wait := rt.invoke(abi.SYS_MAKE_WAIT,child)
		if wait <= 0 { rt.exit(1) }
		return wait
	}
}
