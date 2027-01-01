package files

import "os:abi"
import "os:protocol"
import fs "os:storage"
import rt "os:native"

digits :: proc "contextless" (n: u64, buf: ^[20]u8) -> string {
	x := n
	i := len(buf)
	for {
		i -= 1
		buf[i] = u8(x%10)+'0'
		x /= 10
		if x == 0 { break }
	}
	return string(buf[i:])
}

number :: proc "contextless" (n: u64) {
	buf: [20]u8
	rt.write(digits(n, &buf))
}

show :: proc "contextless" (doc: int, h: fs.Header) -> int {
	for i: u64 = 0; i < h.length; {
		_, bytes, rc := fs.rpc(doc, {action = .Read, offset = i, revision = h.revision})
		if rc != 0 { return rc }
		if len(bytes) == 0 { return fs.IO }
		// Output IPC uses the same page.
		buf: [fs.CHUNK]u8
		n := copy(buf[:], transmute([]u8)bytes)
		rt.write(string(buf[:n]))
		i += u64(n)
	}
	rt.write("\r\n")
	return 0
}

saved :: proc "contextless" (h: fs.Header) {
	rt.write("saved revision ")
	number(h.revision)
	rt.write(" (durable)\r\n" if h.durable == 1 else " (volatile)\r\n")
}

copy_file :: proc "contextless" (src, dst: int, verify := false) -> int {
	h, rc := fs.stat(src)
	if rc != 0 { return rc }
	_, _, rc = fs.rpc(dst, {action = .Begin, revision = 0, length = h.length})
	if rc != 0 { return rc }
	for off: u64 = 0; off < h.length; {
		_, data, status := fs.rpc(src, {action = .Read, offset = off, revision = h.revision})
		if status != 0 { return status }
		if len(data) == 0 { return fs.IO }
		buf: [fs.CHUNK]u8
		n := copy(buf[:], transmute([]u8)data)
		_, _, status = fs.rpc(dst, {action = .Write, offset = off}, string(buf[:n]))
		if status != 0 { return status }
		off += u64(n)
	}
	result, _, commit_status := fs.rpc(dst, {action = .Commit}, guard=dst)
	if commit_status != 0 || !verify { return commit_status }
	if result.length != h.length { return fs.IO }
	for off: u64 = 0; off < h.length; {
		_, bytes, status := fs.rpc(src, {action = .Read, offset = off, revision = h.revision})
		if status != 0 { return status }
		buf: [fs.CHUNK]u8
		n := copy(buf[:], transmute([]u8)bytes)
		_, copied, check := fs.rpc(dst, {action = .Read, offset = off, revision = result.revision})
		if check != 0 { return check }
		if n == 0 || copied != string(buf[:n]) { return fs.IO }
		off += u64(n)
	}
	return 0
}

copy_tree :: proc "contextless" (src, parent: int, key: string, depth: int) -> int {
	if depth > 6 { return abi.NO_SPACE }
	kind := rt.invoke(abi.SYS_ENDPOINT_INFO, src)
	if kind < 0 { return kind }
	if kind == abi.REPLY_VALUE {
		dst := fs.prepare_create(parent, key, false)
		if dst < 0 { return dst }
		defer rt.close(dst)
		return copy_file(src, dst)
	}
	dst := fs.open(parent, .Make, key, true)
	if dst < 0 { return dst }
	defer rt.close(dst)
	cursor := fs.open(src, .List)
	if cursor < 0 { return cursor }
	defer rt.close(cursor)
	entries := fs.Listing{cursor=cursor}
	for {
		child_name, directory, rc := fs.next_entry(&entries)
		if rc == abi.NOT_FOUND { return 0 }
		if rc != 0 { return rc }
		child := fs.open(src, .Directory if directory else .Open, child_name)
		if child < 0 { return child }
		rc = copy_tree(child, dst, child_name, depth+1)
		rt.close(child)
		if rc != 0 { return rc }
	}
}

run :: proc "contextless" (obj: int, cmd, arg: string, creating := false) -> int {
	switch cmd {
	case "ls":
		entries := fs.Listing{cursor=obj}
		for {
			key, directory, rc := fs.next_entry(&entries)
			if rc == abi.NOT_FOUND { return 0 }
			if rc != 0 { return rc }
			rt.write(key)
			rt.write("/\r\n" if directory else "\r\n")
		}
	case "move": return fs.move(obj, rt.handle("move-to"))
	case "remove":
		h, rc := fs.stat(rt.handle("entry"))
		if rc != 0 { return rc }
		h.action = .Remove
		_, _, rc = fs.rpc(obj, h, arg)
		return rc
	case "relocate":
		// Separate volumes cannot share one metadata publication.
		// The copier receives no authority to delete the source.
		if rc := copy_file(obj, rt.handle("new-file"), true); rc != 0 { return rc }
		rt.write("copy verified, source retained until explicit remove\r\n")
		return 0
	case "copy":
		if dst := rt.handle("new-file"); dst > 0 { return copy_file(obj, dst) }
		return copy_tree(obj, rt.handle("destination"), arg, 0)
	case "edit": return edit(obj, creating)
	}
	h: fs.Header
	if !creating {
		rc: int
		h, rc = fs.stat(obj)
		if rc != 0 { return rc }
	}
	switch cmd {
	case "info":
		rt.write("volume "); number(h.volume)
		rt.write(" object "); number(h.id)
		rt.write(" revision "); number(h.revision)
		rt.write(" bytes "); number(h.length)
		rt.write("\r\n")
		return 0
	case "read": return show(obj, h)
	case "write":
		result, status := fs.replace(obj, h.revision, arg, guard=obj)
		if status == 0 { saved(result) }
		return status
	}
	return abi.INVALID
}

@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	args: rt.Args
	words := rt.args(&args)
	if len(words) == 0 {
		if doc := rt.read_document(); doc > 0 { rt.exit(run(doc, "read", "")) }
	}
	if len(words) != 2 { rt.exit(abi.INVALID) }
	if words[0] == "recover" && rt.handle(protocol.DRAFT_HANDLE) > 0 {
		rt.exit(edit(0, true, words[1] == "check"))
	}
	obj := rt.handle("creation")
	if obj > 0 {
		if words[0] == "mkdir" { rt.exit(fs.apply_create(obj)) }
		if words[0] != "edit" && words[0] != "write" { rt.exit(abi.INVALID) }
		rt.exit(run(obj, words[0], words[1], true))
	}
	rt.exit(run(rt.handle("object"), words[0], words[1]))
}
