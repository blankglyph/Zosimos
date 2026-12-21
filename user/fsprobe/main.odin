// Test-only shell and worker. The worker gets one document and no directory.
package fsprobe

import "os:abi"
import rt "os:native"
import fs "os:storage"

require :: proc "contextless" (ok: bool) {
	if !ok { rt.exit(1) }
}

read :: proc "contextless" (doc: int, expected: string) {
	h, rc := fs.stat(doc)
	require(rc == 0)
	_, bytes, status := fs.rpc(doc, {action = .Read, revision = h.revision})
	require(status == 0 && bytes == expected)
}

check_move_grants :: proc "contextless" (parent: int) {
	project := fs.open(parent, .Directory, "project", true)
	view, control, status := fs.scoped_view(project, true)
	require(status == 0)
	source := fs.open(parent, .Move_From, "B", true)
	target := fs.open(view, .Move_To, "moved", true)
	require(source > 0 && target > 0)
	// Even an exact method and reply-kind match at another server
	// cannot exercise the genuine target's authority.
	require(rt.invoke(abi.SYS_ENDPOINT_INFO, target) == abi.REPLY_VALUE)
	forged := rt.mint_endpoint(rt.message().op)
	require(forged > 0 && fs.move(source, forged) == abi.DENIED)
	require(fs.move(source, source) == abi.DENIED)
	require(fs.withdraw(control) == 0)
	require(rt.invoke(abi.SYS_ENDPOINT_INFO, target) == abi.CLOSED)
	require(fs.open(project, .Open, "moved") == abi.NOT_FOUND)
	fresh := fs.open(project, .Move_To, "moved", true)
	copy := rt.duplicate(source)
	require(fs.move(copy, fresh) == 0 && fs.move(source, fresh) == abi.DENIED)
	require(fs.open(parent, .Open, "B") == abi.NOT_FOUND)
	back := fs.open(project, .Move_From, "moved", true)
	original := fs.open(parent, .Move_To, "B", true)
	require(fs.move(back, original) == 0)
	for h in ([10]int{project, view, control, source, target, forged, fresh, copy, back, original}) {
		if h > 0 { require(rt.close(h) == 0) }
	}
	rt.write("move authority passed\r\n")
}

check_scopes :: proc "contextless" (parent, independent: int) {
	project := fs.open(parent, .Make, "project", true)
	note := fs.prepare_create(project, "note", false)
	require(project > 0 && note > 0)
	info, saved := fs.replace(note, 0, "original")
	require(saved == 0)
	view, control, rc := fs.scoped_view(parent, true)
	other, second, ok := fs.scoped_view(parent)
	require(rc == 0 && ok == 0)
	require(fs.open(view, .Scope) == abi.DENIED && fs.open(view, .Revoker) == abi.DENIED)
	require(fs.open(other, .Open, "A", true) == abi.DENIED)
	nested := fs.open(view, .Directory, "project", true)
	doc := fs.open(nested, .Open, "note", true)
	alias := rt.duplicate(doc)
	reopened := 0
	if info.durable == 1 {
		reopened = fs.reopen(nested, info.volume, info.id, false)
		require(reopened > 0)
	}
	// Both forms of navigation must stay in the boundary's group, even
	// when the parent is the same object as the independent root.
	listing := fs.open(nested, .List)
	directory, stat_rc := fs.stat(listing)
	require(stat_rc == 0 && rt.close(listing) == 0)
	query := fs.Header{action=.Locate, id=directory.id, volume=directory.volume, durable=directory.durable}
	_, _, names := fs.rpc(view, query, handle=true)
	query.action, query.offset, query.writable = .Ascend, 1, 1
	_, _, ancestor := fs.rpc(view, query, handle=true)
	require(names > 0 && ancestor > 0)
	cursor := fs.list(view, "A")
	sibling := fs.open(other, .Open, "A")
	require(cursor > 0 && alias > 0 && sibling > 0)
	_, _, status := fs.rpc(doc, {action=.Begin, revision=info.revision, length=5})
	require(status == 0)
	require(fs.withdraw(doc) == abi.DENIED)
	// Keep a helper blocked on a separate synchronization call, with
	// both the delegated grant and a local copy live during withdrawal.
	gate := rt.mint_endpoint(1)
	worker := rt.launch_on(rt.handle("os.launcher"), []rt.Grant{{"gate", gate}, {"note", alias}}, "scoped")
	require(worker > 0 && rt.receive().op == 1)
	require(fs.withdraw(control) == 0 && fs.withdraw(control) == abi.CLOSED)
	rt.message()^ = {}
	rt.reply(0)
	result, waited := rt.wait(worker)
	require(waited == 0 && result.kind == .Exited && result.exit_code == 0)
	rt.close(gate)
	require(fs.open(view, .Open, "A") == abi.CLOSED && fs.open(nested, .Open, "note") == abi.CLOSED)
	require(fs.open(ancestor, .List) == abi.CLOSED && rt.close(ancestor) == 0)
	_, _, gone := fs.rpc(names, {action=.Next})
	require(gone == abi.CLOSED && rt.close(names) == 0)
	pages := fs.Listing{cursor=cursor}
	_, _, revoked := fs.next_entry(&pages)
	require(revoked == abi.CLOSED)
	for h in ([4]int{doc, alias, cursor, reopened}) {
		if h <= 0 { continue }
		_, result := fs.stat(h)
		require(result == abi.CLOSED)
		rt.close(h)
	}
	read(sibling, "winner")
	read(independent, "winner")
	read(note, "original")
	require(fs.withdraw(second) == 0)
	for h in ([8]int{project, note, view, control, other, second, nested, sibling}) {
		require(rt.close(h) == 0)
	}
	rt.write("scoped withdrawal passed\r\n")
}

@(export)
user_main :: proc "c" () -> ! {
	if rt.program() == "scoped" {
		doc := rt.handle("note")
		alias := rt.duplicate(doc)
		require(alias > 0 && rt.handle(fs.NAMESPACE) < 0)
		require(rt.request(rt.handle("gate"), 1, "") == 0)
		for h in ([2]int{doc, alias}) {
			_, rc := fs.stat(h)
			require(rc == abi.CLOSED)
		}
		rt.exit(0)
	}
	if rt.program() == "delayed" {
		// Let the other provider enter a slow request before this read.
		rt.wait_any([]int{abi.SELF}, 50)
		read(rt.handle("note"), "sibling")
		rt.exit(0)
	}
	if rt.program() == "reader" {
		doc := rt.handle("note")
		require(doc > 0 && rt.handle(fs.NAMESPACE) < 0 && rt.handle("disk") < 0)
		for i in abi.SELF+1..<abi.HANDLE_COUNT {
			grant := rt.invoke(abi.SYS_STARTUP_HANDLE, i)
			require(grant == abi.CLOSED || grant == doc)
		}
		read(doc, "winner")
		alias := rt.duplicate(doc)
		require(alias > 0 && fs.open(alias, .Open, "B") == abi.DENIED)
		_, rc := fs.replace(alias, 2, "denied")
		require(rc == abi.DENIED)
		require(rt.invoke(abi.SYS_ATTACH, doc, 5) == abi.DENIED)
		rt.exit(0)
	}
	// Leave room to exhaust the server's 24 sessions before exhausting
	// the probe's own handle table. This diagnostic never manages apps.
	for name in ([]string{fs.STAGE_ACCESS, fs.INSTALL_ACCESS}) {
		if h := rt.handle(name); h > 0 { require(rt.close(h) == 0) }
	}
	ns := rt.handle(fs.NAMESPACE)
	parent := rt.request(ns, fs.RESOLVE, "documents")
	a := fs.prepare_create(parent, "A", false)
	b := fs.prepare_create(parent, "B", false)
	require(a > 0 && b > 0)
	_, status := fs.replace(b, 0, "sibling")
	require(status == 0)
	_, status = fs.replace(a, 0, "")
	require(status == 0)
	other := fs.open(parent, .Open, "A", true)
	_, _, status = fs.rpc(other, {action = .Begin, length = 0, revision = 1})
	require(status == 0)
	_, status = fs.replace(a, 1, "winner")
	require(status == 0)
	_, _, status = fs.rpc(other, {action = .Commit})
	require(status == fs.CONFLICT)
	reader := fs.open(parent, .Open, "A")
	child := rt.launch_on(rt.handle("os.launcher"), []rt.Grant{{"note", reader}}, "reader")
	out, rc := rt.wait(child)
	require(rc == 0 && out.kind == .Exited && out.exit_code == 0)
	read(a, "winner")
	read(b, "sibling")
	rt.write("document isolation and conflict passed\r\n")
	check_scopes(parent, a)
	check_move_grants(parent)
	read(b, "sibling")
	for _ in 0..<48 {
		stale := fs.open(parent, .Open, "A")
		require(stale > 0 && rt.close(stale) == 0)
	}
	// Four document sessions are still open. The provider has 24 slots.
	extra: [20]int
	for &handle in extra {
		handle = fs.open(parent, .Open, "A")
		require(handle > 0)
	}
	require(fs.open(parent, .Open, "B") == abi.NO_SPACE)
	for handle in extra { require(rt.close(handle) == 0) }
	again := fs.open(parent, .Open, "B")
	require(again > 0 && rt.close(again) == 0)
	h, status2 := fs.stat(a)
	require(status2 == 0)
	if h.durable == 1 {
		_, status = fs.replace(a, h.revision, "published", 991)
		require(status == abi.CLOSED)
		rt.wait_any([]int{abi.SELF}, 150)
		parent = rt.request(ns, fs.RESOLVE, "documents")
		require(fs.reopen(parent, h.volume+1, h.id) == abi.NOT_FOUND)
		a = fs.reopen(parent, h.volume, h.id)
		recovered, result := fs.stat(a)
		require(result == 0 && recovered.revision == h.revision+1 && recovered.token == 991)
		read(a, "published")
		b = fs.open(parent, .Open, "B")
		rt.write("lost reply recovered\r\n")
	}
	tmp := rt.request(ns, fs.RESOLVE, "temporary")
	sibling := fs.open(parent, .Open, "B")
	parallel := rt.launch_on(rt.handle("os.launcher"), []rt.Grant{{"note", sibling}}, "delayed")
	require(parallel > 0 && fs.open(tmp, .Open, "#slow") == abi.NOT_FOUND)
	require(rt.ready(rt.wait_any([]int{parallel}, 0), parallel))
	out, rc = rt.wait(parallel)
	require(rc == 0 && out.kind == .Exited && out.exit_code == 0)
	rt.write("independent read passed\r\n")
	require(tmp > 0 && fs.open(tmp, .Open, "#fault") == abi.CLOSED)
	rt.wait_any([]int{abi.SELF}, 100)
	fresh := rt.request(ns, fs.RESOLVE, "temporary")
	ok := fs.prepare_create(fresh, "ok", false)
	_, status = fs.replace(ok, 0, "")
	require(fresh > 0 && ok > 0 && status == 0)
	read(a, "published" if h.durable == 1 else "winner")
	read(b, "sibling")
	rt.write("provider recovery passed\r\n")
	rt.wait_any([]int{abi.SELF})
	rt.exit(1)
}
