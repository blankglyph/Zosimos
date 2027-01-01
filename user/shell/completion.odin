package shell

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// The decoded strings borrow scratch, never the line or an IPC reply.
Target :: struct {
	kind: Operand,
	start, end: int,
	parent, prefix, suffix, rest: string,
}

completion_target :: proc "contextless" (line: []u8, cursor: int, scratch: ^[LINE_LIMIT]u8, collections, nested: bool) -> Target {
	if cursor < 0 || cursor > len(line) || len(line) > LINE_LIMIT { return {} }
	copy(scratch[:], line)
	at, index := 0, 0
	spec: ^Command_Spec
	installed_name := false
	for {
		for at < cursor && line[at] == ' ' { at += 1 }
		word, n, caret, issue := scan_word(scratch[at:len(line)], cursor-at)
		if cursor <= at+n {
			if caret < 0 { return {} }
			t := Target{kind=.Command, start=at, end=at+n}
			if index > 0 {
				if index > len(spec.operands) { return {} }
				t.kind = spec.operands[index-1]
				if index == 2 && installed_name { t.kind = .Installed }
			}
			left, right := 0, len(word)
			if t.kind == .Directory || t.kind == .Path {
				left, right = caret, caret
				for left > 0 && word[left-1] != '/' { left -= 1 }
				for right < len(word) && word[right] != '/' { right += 1 }
				if right < len(word) { t.kind = .Directory }
			}
			t.parent, t.rest = word[:left], word[right:]
			t.prefix, t.suffix = word[left:caret], word[caret:right]
			return t
		}
		if issue != .None { return {} }
		if index == 0 {
			for &entry in commands {
				if entry.name == word && available(&entry, collections, nested, true) { spec = &entry; break }
			}
			if spec == nil { return {} }
		} else if index == 1 && spec.name == "apps" { installed_name = word == "--remove" || word == "--restore" }
		index += 1
		at += n
	}
}

// Keep the common insertion and a small preview, regardless of how many
// entries match. Copy everything needed before the next cursor request.
Matches :: struct {
	count, size: int,
	common: [LINE_LIMIT]u8,
	directory: bool,
	preview: [4][42]u8,
	width: [4]int,
}

matches_at_caret :: proc "contextless" (t: Target, name: string) -> bool {
	return len(name) >= len(t.prefix)+len(t.suffix) &&
	       name[:len(t.prefix)] == t.prefix && name[len(name)-len(t.suffix):] == t.suffix
}

consider :: proc "contextless" (m: ^Matches, t: Target, name: string, directory := false) {
	if t.kind == .Directory && !directory || !matches_at_caret(t, name) { return }
	for c in transmute([]u8)name { if c < 32 || c >= 127 { return } }
	middle := name[len(t.prefix):len(name)-len(t.suffix)]
	if m.count == 0 {
		m.size = copy(m.common[:], transmute([]u8)middle)
		m.directory = directory
	} else {
		m.size = min(m.size, len(middle))
		for i in 0..<m.size {
			if m.common[i] != middle[i] { m.size = i; break }
		}
	}
	if m.count < len(m.preview) {
		row := m.preview[m.count][:]
		n := copy(row, transmute([]u8)name)
		if len(name)+int(directory) > len(row) {
			copy(row[len(row)-3:], transmute([]u8)string("..."))
		} else if directory {
			row[n] = '/'
			n += 1
		}
		m.width[m.count] = n
	}
	m.count += 1
}

match_commands :: proc "contextless" (m: ^Matches, t: Target, collections, nested: bool) {
	for &spec in commands {
		if available(&spec, collections, nested, true) { consider(m, t, spec.name) }
	}
	if t.kind == .Topic { consider(m, t, "keys") }
}

// Re-encode just the active word. Check the whole edit, including any
// quoting, before modifying either the draft or its caret.
apply_completion :: proc "contextless" (m: ^Matches, t: Target, buf: ^[LINE_LIMIT]u8, length, cursor: ^int) -> bool {
	if m.count == 0 || m.count > 1 && m.size == 0 { return false }
	unique := m.count == 1
	slash := unique && m.directory && t.rest == ""
	word: [LINE_LIMIT]u8
	n := 0
	for part in ([6]string{t.parent, t.prefix, string(m.common[:m.size]), t.suffix, "/" if slash else "", t.rest}) {
		if len(part) > len(word)-n { return false }
		n += copy(word[n:], transmute([]u8)part)
	}
	at := len(t.parent)+len(t.prefix)+m.size
	if unique { at = n-len(t.rest)+int(t.rest != "") }

	quote: u8
	if t.start < t.end && (buf[t.start] == '"' || buf[t.start] == '\'') {
		quote = buf[t.start]
		if quote == '\'' {
			for c in word[:n] { if c == '\'' { quote = '"'; break } }
		}
	}
	encoded: [2*LINE_LIMIT+2]u8
	size, caret := 0, 0
	if quote != 0 { encoded[0] = quote; size += 1 }
	for c, i in word[:n] {
		if i == at { caret = size }
		if quote != '\'' && (c == '\\' || c == '"' || quote == 0 && (c == ' ' || c == '\'')) {
			encoded[size] = '\\'
			size += 1
		}
		encoded[size] = c
		size += 1
	}
	if at == n { caret = size }
	if quote != 0 { encoded[size] = quote; size += 1 }
	new_length := length^-(t.end-t.start)+size
	if new_length > len(buf) { return false }
	if unique && !m.directory {
		// Reuse an existing separator. Space is optional at the line limit.
		caret = size
		if t.end < length^ {
			caret += 1
		} else if new_length < len(buf) {
			encoded[size] = ' '
			size += 1
			caret += 1
			new_length += 1
		}
	}
	copy(buf[t.start+size:new_length], buf[t.end:length^])
	copy(buf[t.start:], encoded[:size])
	length^, cursor^ = new_length, t.start+caret
	return true
}

// The main shell can already inspect this inventory. Never cache a
// completion as launch authority, or apply a partial scan after an update.
match_installed :: proc "contextless" (m: ^Matches, t: Target) -> bool {
	manager := rt.handle(fs.INSTALL_ACCESS)
	rt.message()^ = {op=fs.INSTALL_RESOLVE}
	root := rt.invoke(abi.SYS_CALL, manager, 0, abi.REPLY_HANDLE)
	if root <= 0 { return false }
	cursor := open_object(root, .Inventory)
	rt.close(root)
	if cursor <= 0 { return false }
	defer rt.close(cursor)
	for {
		_, data, rc := fs.rpc(cursor, {action=.Next}, guard=operation.ticket)
		if rc == abi.NOT_FOUND { return true }
		r: fs.Registration
		if rc != 0 || !fs.decode_registration(data, &r) { return false }
		consider(m, t, string(r.build.command[:r.build.length]))
	}
}

complete_line :: proc "contextless" (buf: ^[LINE_LIMIT]u8, length, cursor: ^int) -> bool {
	scratch: [LINE_LIMIT]u8
	t := completion_target(buf[:length^], cursor^, &scratch, namespace > 0, workspace)
	m: Matches
	if t.kind == .Literal { return false }
	if t.kind == .Command || t.kind == .Topic { match_commands(&m, t, namespace > 0, workspace) }
	personal := !workspace && (t.kind == .Command && rt.handle(protocol.PREPARE_APP) > 0 || t.kind == .Installed)
	if personal || t.kind == .Directory || t.kind == .Path {
		if begin_operation("completion") != 0 { return false }
		matched := false
		if personal {
			candidates := m
			if match_installed(&candidates, t) { m = candidates }
			matched = m.count > 0 // local commands remain available offline
		} else { matched = match_paths(&m, t) }
		if end_operation() {
			// Remove the editable suffix before renewing its grants. The
			// first READ activates a freshly emptied queue before redraw.
			if rt.replace_line(line_editor, nil, 0) != 0 { rt.exit(1) }
			activate(.Restart)
			if _, rc := rt.try_read(keyboard, scratch[:1]); rc != abi.WOULD_BLOCK { rt.exit(1) }
			return true // Restore the unchanged draft and caret.
		}
		if !matched { return false }
	}
	if m.count > 1 && m.size == 0 {
		print("\r\n")
		for i in 0..<min(m.count, len(m.preview)) {
			print(string(m.preview[i][:m.width[i]]))
			print("\r\n")
		}
		if m.count > len(m.preview) { print("...\r\n") }
		print(PROMPT)
		return true
	}
	return apply_completion(&m, t, buf, length, cursor)
}
