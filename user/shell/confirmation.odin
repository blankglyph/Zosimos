package shell

import "os:abi"
import rt "os:native"
import "os:protocol"
import "os:sha256"
import fs "os:storage"

Confirmation :: struct {
	child, stage, control, input, line: int,
}

// Take the keyboard from this shell for a question, if it has one to give back.
open_prompt :: proc "contextless" (p: ^Confirmation) -> int {
	if foreground <= 0 { return 0 }
	p.control = rt.foreground_grant(foreground, .Editor)
	if p.control <= 0 { return p.control }
	drop_pair()
	return 0
}

close_prompt :: proc "contextless" (p: ^Confirmation) {
	if p.control <= 0 { return }
	if p.input > 0 { rt.close(p.input) }
	if p.line > 0 { rt.close(p.line) }
	rt.close(p.control)
}

// Use a temporary interactive context, keeping the install command
// tracked for Ctrl+C. Only this shell ever gets its reader and line.
prompt_input :: proc "contextless" (p: ^Confirmation) -> int {
	if p.control == 0 {
		// The diagnostic UART has no foreground generations. Drain any
		// pending typeahead and refuse a continuously busy stream.
		buf: [protocol.MAX_READ]u8
		for _ in 0..<8 {
			_, rc := rt.try_read(keyboard, buf[:])
			if rc == abi.WOULD_BLOCK { p.input = keyboard; return 0 }
			if rc != 0 { return rc }
		}
		return abi.CANCELLED
	}
	action := protocol.Foreground_Request.Begin
	if p.input > 0 {
		rt.close(p.line)
		rt.close(p.input)
		action = .Rotate
	}
	p.input, p.line = rt.foreground_pair(p.control, action)
	return min(0, p.input)
}

prompt_key :: proc "contextless" (p: ^Confirmation) -> (u8, int) {
	key: [1]u8
	// A question the shell asks for itself has no worker and may have no ticket.
	watches: [3]int
	n := 0
	for h in ([3]int{p.child, p.input, p.stage}) { if h > 0 { watches[n] = h; n += 1 } }
	for {
		_, rc := rt.try_read(p.input, key[:])
		if rc != abi.WOULD_BLOCK { return key[0], rc }
		events, status := rt.wait_events(watches[:n])
		if status != 0 { return 0, status }
		if events.result.closed != 0 || rt.is_ready(&events, p.child) { return 0, abi.CLOSED }
	}
}

// A command is an arbitrary counted selector. Escape control characters,
// quotes and non-ASCII bytes. Never display a truncated selector as complete.
escaped_name :: proc "contextless" (c: ^fs.Candidate, buf: ^[4*255]u8) -> string {
	hex := "0123456789abcdef"
	n := 0
	for b in c.command[:c.length] {
		if b >= 32 && b <= 126 && b != '"' && b != '\\' {
			buf[n] = b
			n += 1
		} else {
			buf[n], buf[n+1], buf[n+2], buf[n+3] = '\\', 'x', hex[b>>4], hex[b&15]
			n += 4
		}
	}
	return string(buf[:n])
}

INLINE_NAME :: 28
review_name :: proc "contextless" (p: ^Confirmation, label, name: string) -> int {
	if len(name) <= INLINE_NAME { return 0 }
	for pos := 0; pos < len(name); {
		print(label); print(" command (escaped bytes)\r\n")
		for _ in 0..<6 {
			end := min(pos+40, len(name))
			print(name[pos:end]); print("\r\n")
			pos = end
		}
		print("Space to continue, Esc to cancel")
		if rc := prompt_input(p); rc != 0 { return rc }
		key, rc := prompt_key(p)
		print("\r\n")
		if rc != 0 { return rc }
		if key != ' ' { return abi.CANCELLED }
	}
	return 0
}

review_build :: proc "contextless" (label, name: string, digest: [32]u8) {
	print(label); print(" SHA-256 ")
	if len(name) <= INLINE_NAME { print("\""); print(name); print("\"") }
	else { print("(name shown separately)") }
	key := sha256.hex(digest)
	print("\r\n"); print(string(key[:32])); print("\r\n"); print(string(key[32:])); print("\r\n")
}

confirm_update :: proc "contextless" (child, stage: int, old: ^fs.Registration, c: ^fs.Candidate, restore: ^Restore) -> int {
	p := Confirmation{child=child, stage=stage}
	if rc := open_prompt(&p); rc != 0 { return rc }
	defer close_prompt(&p)
	before, after: [4*255]u8
	a, b := escaped_name(&old.build, &before), escaped_name(c, &after)
	current, target := "Old", "New"
	if restore != nil { current, target = "Now", "Next" }
	if old.id != 0 {
		if rc := review_name(&p, current, a); rc != 0 { return rc }
	}
	if rc := review_name(&p, target, b); rc != 0 { return rc }
	window := protocol.window_request(c.requested)
	if old.id != 0 { review_build(current, a, old.build.digest) }
	review_build(target, b, c.digest)
	if restore == nil && !window && !protocol.window_request(old.build.requested) {
		print("Rev "); print_number(old.revision); print(" Both use os.output\r\n")
	} else {
		if old.id != 0 {
			print("Revision "); print_number(old.revision); print("\r\n")
			print("Space to review access, Esc to cancel")
			if rc := prompt_input(&p); rc != 0 { return rc }
			key, rc := prompt_key(&p)
			print("\r\n")
			if rc != 0 { return rc }
			if key != ' ' { return abi.CANCELLED }
			print(current); print(" "); print(protocol.request_text(old.build.requested)); print("\r\n")
		}
		print(target); print(" "); print(protocol.request_text(c.requested)); print("\r\n")
		if restore != nil {
			state := [4]string{"Neither", "Now only", "Next only", "Both"}
			print("Next launch compatible with this OS.\r\nRunning when checked  ")
			print(state[restore.running])
			print("\r\nOpen instances keep their build.\r\n")
		}
		if window {
			print("Older systems may block app changes\r\nor all disk writes. Keep this OS.\r\n")
		}
		if old.id == 0 {
			print("Install? Type yes + Enter or Esc> ")
			return prompt_yes(&p)
		}
	}
	if restore != nil { print("Restore? Type yes + Enter or Esc> ") }
	else { print("Replace? Type yes + Enter or Esc> ") }
	return prompt_yes(&p)
}

// Only a whole fresh answer counts. Earlier typing never reaches this reader,
// and an answer that lost a key is not an answer.
prompt_yes :: proc "contextless" (p: ^Confirmation) -> int {
	if rc := prompt_input(p); rc != 0 { return rc }
	defer print("\r\n")
	answer := "yes"
	for i in 0..=len(answer) {
		key, rc := prompt_key(p)
		if rc != 0 { return rc }
		if i == len(answer) && (key == '\r' || key == '\n') { return 0 }
		if i == len(answer) || key != answer[i] { return abi.CANCELLED }
		print(answer[i:i+1])
	}
	return abi.CANCELLED
}
