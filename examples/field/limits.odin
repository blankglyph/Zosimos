#+build freestanding
package field

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// Optional application-side contract checks. The installed OS, startup
// declaration and grant set are identical to the regular Field build.
CHECK_SCOPE :: #config(FIELD_CHECK_SCOPE,false)
when CHECK_SCOPE {
	// Diagnostic package only. A duplicated handle refers to the original
	// writer. Picking the file again after revocation creates a new writer.
	prior_save: fs.Header

	check_saved :: proc "contextless" (file: int, committed: fs.Header) {
		handle := rt.duplicate(file)
		if handle <= 0 { rt.exit(58) }
		defer rt.close(handle)
		prior_save.action = .Recover_Save
		confirmed,body,rc := fs.rpc(handle,prior_save,guard=handle)
		if rc != 0 || body != "" || confirmed.token != committed.token ||
		   confirmed.id != committed.id || confirmed.revision != committed.revision { rt.exit(59) }
	}

	check_reselection :: proc "contextless" (file: int, q: protocol.Window_File) -> bool {
		if prior_save.token == 0 || q.edit != 1 || q.object != prior_save.id ||
		   q.volume != prior_save.volume || q.revision != prior_save.revision+1 { return false }
		_,_,rc := fs.rpc(file,prior_save,guard=file)
		if rc != abi.DENIED { rt.exit(60) }
		return true
	}

	check_start :: proc "contextless" (w: ^rt.Window) {
		for name in fs.NAMES { if rt.handle(name) != abi.NOT_FOUND { rt.exit(42) } }
		for name in ([]string{protocol.KEYBOARD,protocol.DISPLAY,protocol.POWER,"actions","paint","renderer","windows","choose-file"}) {
			if rt.handle(name) != abi.NOT_FOUND { rt.exit(43) }
		}
		if rt.window_endpoint(w,false) != abi.DENIED { rt.exit(44) }
		if rt.invoke(abi.BUFFER_SELF,protocol.LARGE_VIEW_PAGES) != abi.DENIED ||
		   rt.invoke(abi.BUFFER_READ,protocol.CLIENT_SCENE_PAGES) != abi.DENIED { rt.exit(45) }
		_,rc := rt.selected_file(w)
		if rc != abi.NOT_FOUND { rt.exit(46) }
	}

	// Rejected offers must release the writer without consuming sequence
	// one. The following real repaint must still reach the screen.
	check_submission :: proc "contextless" (w: ^rt.Window) {
		past := w^
		past.event.proposal -= 1
		if rt.submit_window(&past,0,2400,1228800) != abi.CANCELLED { rt.exit(50) }
		oversize := w^
		oversize.event.size = {961,576}
		if rt.submit_window(&oversize,0,2883,protocol.CLIENT_BYTES) != abi.CANCELLED { rt.exit(51) }
		for row in ([][3]u64{{0,2399,1228800},{0,2400,1228799},{1,2400,1228800}}) {
			if rt.submit_window(w,row[0],row[1],row[2]) != abi.INVALID { rt.exit(52) }
		}
		if w.sequence != 0 { rt.exit(53) }
	}

	// The paired reuse fixture launches the same package twice in
	// succession and compares both packets with the retired originals.
	check_previous :: proc "contextless" (w: ^rt.Window, offset,stride,limit: u64) {
		if w.instance <= 1 || w.event.proposal != 1 { return }
		prior := w^
		prior.event.instance -= 1
		prior.event.close = 1
		if rt.submit_window(&prior,offset,stride,limit) != abi.DENIED { rt.exit(54) }
		if rt.answer_close(&prior,true) != abi.DENIED { rt.exit(55) }
		if prior.sequence != 0 { rt.exit(56) }
	}

	check_selected :: proc "contextless" (h: int,q: protocol.Window_File) {
		for op in ([]fs.Action{.List,.Ascend,.Inventory,.Scope,.Manage}) {
			_,_,rc := fs.rpc(h,{action=op},guard=h)
			if rc != abi.DENIED { rt.exit(47) }
		}
		_,_,rc := fs.rpc(h,{action=.Open},"other",guard=h)
		if rc != abi.DENIED || fs.open(h,.Open,"other") != abi.DENIED { rt.exit(48) }
		if q.edit == 0 {
			_,_,start := fs.rpc(h,{action=.Begin_Save,revision=q.revision,length=1},guard=h)
			if start != abi.DENIED { rt.exit(49) }
		}
	}
}
