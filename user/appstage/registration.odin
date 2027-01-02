package appstage

import "os:abi"
import app "os:application"
import rt "os:native"
import "os:sha256"
import "os:protocol"
import fs "os:storage"

// Only the main shell can create the installation plan. The worker
// gets a grant for that exact plan or a read-only reconciliation cursor.
ask_shell :: proc "contextless" (review: int, action: fs.Action, data := "") -> int {
	lifetime := rt.mint_endpoint(fs.INSTALL_LIFETIME)
	if lifetime < 0 { return lifetime }
	defer rt.close(lifetime)
	m := rt.message()
	m^ = {op=fs.INSTALL_REVIEW}
	if !fs.encode(m, {action=action}, data) { return abi.INVALID }
	rt.handle_list()[0] = u64(lifetime)
	return rt.invoke(abi.SYS_CALL, review, 1, abi.REPLY_HANDLE)
}

removal_session :: proc "contextless" (manager: int, action: fs.Action) -> int {
	rt.message()^ = {op=fs.UNINSTALL_RESOLVE}
	root := rt.invoke(abi.SYS_CALL, manager, 0, abi.REPLY_HANDLE)
	if root <= 0 { return root }
	defer rt.close(root)
	return fs.open(root, action, guard=root)
}

install_issue :: proc "contextless" (rc: int) -> string {
	switch rc {
	case fs.CONFLICT: return "Changed. Check apps before retrying."
	case fs.EXISTS: return "Command in use. Choose another name."
	case abi.NO_SPACE: return "No space. Check storage or apps --prune."
	case fs.NEWER_APP: return "Use a newer Zosimos to manage apps."
	case fs.CORRUPT: return "Damaged installation. Check storage."
	case abi.CLOSED, fs.OFFLINE: return "Apps unavailable. Check storage."
	case fs.IO: return "Install failed. Check storage."
	}
	return "Access denied. Check storage access."
}

matches :: proc "contextless" (r: ^fs.Registration, p: fs.Header, seal: u64, c: ^fs.Candidate, previous: ^fs.Registration) -> bool {
	if previous.id != 0 && (r.installation != previous.installation || r.active != previous.rollback ||
	   r.rollback != previous.active || r.previous != previous.build.digest) { return false }
	return r.volume == p.volume && (p.id == 0 || r.id == p.id) && r.revision == p.offset &&
	       r.token == p.token && r.active == seal && r.build == c^
}

UNRESOLVED :: "Install uncertain. Check apps before retry."
UNCHANGED :: "Install not applied. Check apps."

// Never replay an uncertain update. An absent first record or the
// original revision proves non-publication only on the same volume.
reconcile :: proc "contextless" (manager: int, p: fs.Header, seal: u64, c: ^fs.Candidate, previous: ^fs.Registration) -> string {
	end := rt.monotonic_ns()+3_000_000_000
	for rt.monotonic_ns() < end {
		rt.invoke(abi.SYS_SLEEP_TICK)
		inventory := ask_shell(manager, .Inventory)
		if inventory <= 0 { continue }
		defer rt.close(inventory)
		_, data, rc := fs.rpc(inventory, {action=.Confirm_Registration, volume=p.volume}, string(c.app_id[:]), guard=inventory)
		if rc == abi.CLOSED || rc == fs.OFFLINE || rc == fs.CONFLICT { continue }
		if rc == abi.NOT_FOUND && p.id == 0 { return UNCHANGED }
		r: fs.Registration
		if rc != 0 || !fs.decode_registration(data, &r) { return UNRESOLVED }
		if matches(&r, p, seal, c, previous) { return "" }
		if previous.id != 0 && previous^ != r { return UNRESOLVED }
		if r.volume == p.volume && r.build.app_id == c.app_id && r.id == p.id && r.revision == p.revision {
			return UNCHANGED
		}
		return UNRESOLVED
	}
	return UNRESOLVED
}

publish :: proc "contextless" (manager, stage: int, p: fs.Header, seal: u64, c: ^fs.Candidate, previous: ^fs.Registration) -> string {
	_, data, rc := fs.rpc(stage, {action=.Register, token=p.token}, guard=stage)
	r: fs.Registration
	if rc == fs.UNCERTAIN || rc == abi.CLOSED || rc == abi.INVALID ||
	   rc == 0 && (!fs.decode_registration(data, &r) || !matches(&r, p, seal, c, previous)) {
		if issue := reconcile(manager, p, seal, c, previous); issue != "" { return issue }
		write("Confirmed after storage recovery.\r\n")
	} else if rc != 0 { return install_issue(rc) }
	if previous.id != 0 { write("Restored. Previous build kept.\r\n") }
	else if p.offset == p.revision { write("Already installed. Verified again.\r\n") }
	else if p.id != 0 { write("Updated. Previous build kept.\r\n") }
	else { write("Installed. Use apps to check the build.\r\n") }
	return ""
}

number :: proc "contextless" (value: u64) {
	buf: [20]u8
	i, n := len(buf), value
	for {
		i -= 1
		buf[i] = '0'+u8(n%10)
		n /= 10
		if n == 0 { break }
	}
	write(string(buf[i:]))
}

// A selector may contain control bytes. Never render a misleading
// truncated name, even when the registration is otherwise valid.
show :: proc "contextless" (r: ^fs.Registration) {
	name := r.build.command[:r.build.length]
	safe := len(name) <= 32
	for c in name { if c < 32 || c > 126 || c == '"' || c == '\\' { safe = false } }
	if safe {
		write("Command \"")
		write(string(name))
		write("\"\r\n")
	} else {
		write("Hidden command. ID ")
		number(r.id)
		write("\r\n")
	}
	write("Revision ")
	number(r.revision)
	if protocol.window_request(r.build.requested) {
		if !protocol.executable_request(r.build.requested) { write("  Needs window interface 1") }
		else { write("  Window 1") }
	} else if !protocol.executable_request(r.build.requested) { write("  Needs newer Zosimos") }
	if r.rollback != 0 { write("  Rollback") }
	key := sha256.hex(r.build.digest)
	write("\r\nPackage SHA-256\r\n")
	write(string(key[:32]))
	write("\r\n")
	write(string(key[32:]))
	write("\r\n")
}

manage :: proc "contextless" (inventory, prune: int) -> string {
	if prune > 0 {
		h, extra, rc := fs.rpc(prune, {action=.Prune}, guard=prune)
		if rc == fs.UNCERTAIN || rc == abi.CLOSED || rc == abi.INVALID || extra != "" {
			return "Cleanup uncertain. Retry apps --prune."
		}
		if rc != 0 { return install_issue(rc) }
		write("Unused builds removed ")
		number(h.length)
		write("\r\n")
		return ""
	}
	for i := 0; ; i += 1 {
		_, data, rc := fs.rpc(inventory, {action=.Next}, guard=inventory)
		if rc == abi.NOT_FOUND {
			if i == 0 { write("No personal apps installed.\r\n") }
			return ""
		}
		if rc != 0 { return install_issue(rc) }
		r: fs.Registration
		if !fs.decode_registration(data, &r) { return app.INVALID_REPLY }
		show(&r)
	}
}
