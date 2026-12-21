package shell

import "os:abi"
import rt "os:native"
import fs "os:storage"

// Check each matching binding through the same resolver used by cd.
// Workspace shells have only their supplied roots and local aliases.
match_root :: proc "contextless" (m: ^Matches, t: Target, key: string) -> bool {
	buf: [32]u8
	buf[0] = '@'
	n := copy(buf[1:], transmute([]u8)key)
	name := string(buf[:n+1])
	if !matches_at_caret(t, name) { return true }
	handle := resolve(key)
	if handle == abi.NOT_FOUND || handle == abi.CLOSED { return true }
	if handle <= 0 { return false }
	rt.close(handle)
	consider(m, t, name, true)
	return true
}

match_paths :: proc "contextless" (m: ^Matches, t: Target) -> bool {
	if t.parent == "" && (len(t.prefix) > 0 && t.prefix[0] == '@' ||
	                       t.prefix == "" && len(t.suffix) > 0 && t.suffix[0] == '@') {
		for &a in aliases {
			if a.handle > 0 && !match_root(m, t, string(a.name[:a.size])) { return false }
		}
		names := WORKSPACE_NAMES[:] if workspace else fs.NAMES[:]
		for name in names { if !match_root(m, t, name) { return false } }
		return true
	}

	path: Path
	if normalize(&path, t.parent) != "" { return false }
	dir := walk(&path, writable=false)
	if dir <= 0 { return false }
	defer rt.close(dir)
	cursor := fs.list(dir, t.prefix, t.suffix, t.kind == .Directory, guard=operation.ticket)
	if cursor <= 0 { return false }
	defer rt.close(cursor)

	// Discard even a seemingly unique match until the validated end.
	entries := fs.Listing{cursor=cursor}
	for {
		name, directory, status := fs.next_entry(&entries, guard=operation.ticket)
		if status == abi.NOT_FOUND { return true }
		if status != 0 || !matches_at_caret(t, name) || t.kind == .Directory && !directory { return false }
		// A literal leading @ is addressable as ./@name.
		if t.parent == "" && name[0] == '@' { continue }
		consider(m, t, name, directory)
	}
}
