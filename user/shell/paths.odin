package shell

import "os:abi"
import fs "os:storage"
import rt "os:native"

// The binding and working directory can share a handle at the root.
// Keep the actual boundary across provider loss, even for a RAM volume
// whose next instance may reuse the very same object numbers.
current: struct {
	label: [32]u8,
	size: int,
	root, dir: int,
}

// Only an explicit @ selects a binding. Keep leading parent steps
// separate from the child names so no lookup depends on a printed path.
Path :: struct {
	binding: string,
	up: u64,
	bytes: [LINE_LIMIT]u8,
	n: int,
}

pop :: proc "contextless" (p: ^Path) -> string {
	end := p.n
	for p.n > 0 && p.bytes[p.n-1] != '/' { p.n -= 1 }
	result := string(p.bytes[p.n:end])
	if p.n > 0 { p.n -= 1 }
	return result
}

ROOT_MESSAGE :: "At collection root. Use collections.\r\n"
LONG_PATH :: "Path too long. Shorten it or use bind.\r\n"

// Completion silently rejects a malformed or inaccessible parent.
normalize :: proc "contextless" (p: ^Path, arg: string) -> string {
	p^ = {}
	if len(arg) > 0 && arg[0] == '/' { return "Start with @collection or a relative path.\r\n" }
	for start := 0; start < len(arg); {
		end := start
		for end < len(arg) && arg[end] != '/' { end += 1 }
		part := arg[start:end]
		explicit := start == 0 && arg[0] == '@'
		start = end+1
		if explicit {
			if len(part) < 2 || len(part) > 32 || !fs.valid_name(part[1:]) {
				return "Use collections to find a valid @name.\r\n"
			}
			p.binding = part
			continue
		}
		if part == "." { continue }
		if part == ".." {
			if p.n > 0 { pop(p) }
			else if p.binding != "" { return ROOT_MESSAGE }
			else { p.up += 1 }
			continue
		}
		if len(part) == 0 { return "Empty path name. Remove the extra slash.\r\n" }
		if !fs.valid_name(part) { return "Use names of 1 to 255 bytes.\r\n" }
		if p.n > 0 {
			if p.n == len(p.bytes) { return LONG_PATH }
			p.bytes[p.n] = '/'
			p.n += 1
		}
		if p.n+len(part) > len(p.bytes) { return LONG_PATH }
		p.n += copy(p.bytes[p.n:], transmute([]u8)part)
	}
	return ""
}

command_path :: proc "contextless" (p: ^Path, arg: string) -> bool {
	if len(arg) == 0 { print("Empty path. Supply a name or use .\r\n"); return false }
	if issue := normalize(p, arg); issue != "" { print(issue); return false }
	return true
}

directory_info :: proc "contextless" (dir: int) -> (fs.Header, int) {
	cursor := open_object(dir, .List)
	if cursor < 0 { return {}, cursor }
	defer rt.close(cursor)
	info, _, rc := fs.rpc(cursor, {action=.Stat}, guard=path_guard())
	if rc == 0 && (info.directory != 1 || info.id == 0) { return {}, abi.INVALID }
	return info, rc
}

navigate :: proc "contextless" (root: int, info: fs.Header, up := u64(0), write := false) -> int {
	h := fs.Header{action=.Locate if up == 0 else .Ascend, volume=info.volume, durable=info.durable,
	               id=info.id, offset=up, writable=u8(write)}
	_, _, rc := fs.rpc(root, h, handle=true, guard=path_guard())
	return rc
}

start_path :: proc "contextless" (p: ^Path, writable: bool) -> int {
	if p.binding != "" { return resolve(p.binding[1:]) }
	if current.dir <= 0 { return current.dir }
	if p.up == 0 { return rt.duplicate(current.dir) }
	info, rc := directory_info(current.dir)
	if rc != 0 { return rc }
	h := navigate(current.root, info, p.up, writable && info.writable == 1)
	return abi.CLOSED if h == abi.NOT_FOUND else h
}

// For cd, keep the exact binding used for this walk. Other commands
// release each intermediate handle as soon as they have the next one.
walk :: proc "contextless" (p: ^Path, writable := true, retain: ^int = nil, verify := false) -> int {
	h := start_path(p, writable)
	if h < 0 { return h }
	if verify && p.n == 0 && p.up == 0 {
		// Duplicating a handle alone cannot detect a deleted directory.
		if _, rc := directory_info(h); rc != 0 { rt.close(h); return rc }
	}
	keep_base := retain != nil && p.binding != ""
	base := h
	path := string(p.bytes[:p.n])
	for at := 0; at < len(path); {
		end := at
		for end < len(path) && path[end] != '/' { end += 1 }
		next := open_object(h, .Directory, path[at:end], writable)
		if writable && next == abi.DENIED { next = open_object(h, .Directory, path[at:end]) }
		if !keep_base || at != 0 { rt.close(h) }
		if next < 0 {
			if keep_base { rt.close(base) }
			return next
		}
		h, at = next, end+1
	}
	if keep_base { retain^ = base }
	return h
}

change_directory :: proc "contextless" (p: ^Path) -> int {
	root := current.root
	dir := walk(p, retain=&root, verify=true)
	if dir < 0 { return dir }
	if current.dir > 0 && current.dir != current.root { rt.close(current.dir) }
	if p.binding != "" {
		if current.root > 0 { rt.close(current.root) }
		current.size = copy(current.label[:], transmute([]u8)p.binding)
	}
	current.root, current.dir = root, dir
	return 0
}

print_directory :: proc "contextless" () -> int {
	info, rc := directory_info(current.dir)
	if rc != 0 { return rc }
	if current.dir == current.root {
		print(string(current.label[:current.size]))
		print("\r\n")
		return 0
	}
	cursor := navigate(current.root, info)
	if cursor == abi.NOT_FOUND { return abi.CLOSED }
	if cursor < 0 { return cursor }
	defer rt.close(cursor)
	// Build backwards and only print a complete, consistent result.
	buf: [1024]u8
	at := len(buf)
	for {
		_, part, status := fs.rpc(cursor, {action=.Next}, guard=path_guard())
		if status == abi.NOT_FOUND { break }
		if status == fs.CONFLICT { print("Volume changed. Run pwd again.\r\n"); return 0 }
		if status != 0 { return status }
		if !fs.valid_name(part) { return abi.INVALID }
		if at < current.size+1+len(part) { print(LONG_PATH); return 0 }
		at -= len(part)
		copy(buf[at:], transmute([]u8)part)
		at -= 1
		buf[at] = '/'
	}
	at -= current.size
	copy(buf[at:], current.label[:current.size])
	print(string(buf[at:]))
	print("\r\n")
	return 0
}

// This only selects a transport. The provider authenticates both
// grants even when the two directory headers report the same volume.
same_volume :: proc "contextless" (src, dest: int) -> (bool, int) {
	a, rc := directory_info(src)
	if rc != 0 { return false, rc }
	b, status := directory_info(dest)
	if status != 0 { return false, status }
	if b.writable == 0 { return false, abi.DENIED }
	return a.volume == b.volume && a.durable == b.durable, 0
}

inside_source :: proc "contextless" (source, dest: int) -> (bool, int) {
	info, rc := directory_info(dest)
	if rc != 0 { return false, rc }
	cursor := navigate(source, info)
	if cursor == abi.NOT_FOUND { return false, 0 }
	if cursor < 0 { return false, cursor }
	rt.close(cursor)
	return true, 0
}
