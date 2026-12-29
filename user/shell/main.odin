package shell

import "os:abi"
import fs "os:storage"
import "os:protocol"
import rt "os:native"

LINE_LIMIT :: protocol.LINE_MAX
PROMPT :: "zosimos> "
Words :: [(LINE_LIMIT+1)/2]string // One byte per word plus spaces between words.

Parse_Error :: enum { None, Single_Quote, Double_Quote, Escape, Too_Many }

// Decode one word in place. Completion also needs the decoded caret
// position and accepts an open quote. Never split an escape in two.
scan_word :: proc "contextless" (text: []u8, cursor := -1) -> (string, int, int, Parse_Error) {
	at, size, caret := 0, 0, -1
	quote: u8
	for {
		if at == cursor { caret = size }
		if at == len(text) || quote == 0 && text[at] == ' ' { break }
		c := text[at]
		at += 1
		if c == '\\' && quote != '\'' {
			if at == len(text) { return "", at, -1, .Escape }
			c = text[at]
			at += 1
		} else if quote == 0 && (c == '"' || c == '\'') {
			quote = c
			continue
		} else if quote != 0 && c == quote {
			quote = 0
			continue
		}
		text[size] = c
		size += 1
	}
	issue: Parse_Error
	if quote == '\'' { issue = .Single_Quote }
	if quote == '"' { issue = .Double_Quote }
	return string(text[:size]), at, caret, issue
}

split :: proc "contextless" (text: []u8, words: ^Words) -> (int, Parse_Error) {
	at, count := 0, 0
	for at < len(text) {
		if text[at] == ' ' { at += 1; continue }
		if count == len(words) { return 0, .Too_Many }
		word, n, _, issue := scan_word(text[at:])
		if issue != .None { return 0, issue }
		words[count] = word
		count += 1
		at += n
	}
	return count, .None
}

// The interactive shell cannot continue without its terminal.
print :: proc "contextless" (text: string) {
	_, status := rt.write(text)
	if status != 0 { rt.exit(1) }
}

report_exit :: proc "contextless" (code: int) {
	// Form the magnitude without negating the most negative signed word.
	n := u64(code)
	if code < 0 { n = u64(-(code+1))+1 }
	buf: [20]u8
	at := len(buf)
	for {
		at -= 1
		buf[at] = '0' + u8(n%10)
		n /= 10
		if n == 0 { break }
	}
	if code < 0 { at -= 1; buf[at] = '-' }
	print("command exited with code ")
	print(string(buf[at:]))
	print("\r\n")
}

run :: proc "contextless" (text: []u8) {
	words: Words
	count, issue := split(text, &words)
	if issue != .None { print(parse_message(issue)); return }
	if count == 0 { return }
	if !protocol.valid_selector(words[0]) {
		print("Use a command name of 1 to 255 bytes.\r\n")
		return
	}
	when #config(RECOVERY_TEST, false) {
		if foreground > 0 && words[0] == "test-grid-cadence" &&
		   (count == 1 || count == 2 && words[1] == "long") {
			scroll_grid(600 if count == 2 else 4)
			return
		}
		if count == 1 && foreground > 0 {
			when #config(CONTENTION_TEST, false) {
				switch words[0] {
				case "test-grid-load": measure_contention(); return
				case "test-grid-pause": measure_stall(); return
				case "test-grid-layout": measure_layout(); return
				}
			}
			switch words[0] {
			case "test-grid-repeat": measure_repeat(); return
			case "test-grid-scroll": scroll_grid(); return
			case "test-grid-full": fill_slots(); return
			case "test-grid-hold": hold_waits(false); return
			case "test-grid-exits": hold_waits(true); return
			case "test-grid-free": collect_waits(); return
			case "test-grid-grants": check_handoff(); return
			case "test-grid-reader": launch_fault_reader(); return
			}
		}
		if words[0] == "test-grid-stall" && (count == 1 || (count == 2 && words[1] == "draft" && foreground > 0)) {
			stall_reader(count == 2)
			return
		}
		if count == 1 { recovery_command(words[0]) }
	}
	if words[0] == "ps" || words[0] == "stop" { process_command(words[:count]); return }
	if words[0] == "help" { show_help(words[1:count]); return }
	if words[0] == "shutdown" || words[0] == "reboot" { power_command(words[:count]); return }
	if words[0] == "clear" {
		if foreground <= 0 { print("Use clear in a graphical grid shell.\r\n"); return }
		if count != 1 { show_help(words[:1]); return }
		if rt.clear_foreground(foreground) != 0 { print("Clear failed. Try again in this window.\r\n") }
		return
	}
	if foreground > 0 && words[0] == "edit" &&
	   (count == 1 || count == 3 && words[1] == "discard" && words[2] == "draft") {
		draft_command(count == 3)
		return
	}
	if workspace && words[0] == "exit" {
		if count != 1 { show_help(words[:1]); return }
		if draft_notice() { return }
		rt.exit(0)
	}
	if rc := begin_operation(words[0]); rc < 0 { print(launch_message(rc, .Program)); return }
	if namespace > 0 || workspace {
		if handled, rc := storage_command(words[:count]); handled {
			finish_preparation(rc)
			return
		}
	}
	grants := [1]rt.Grant{{protocol.OUTPUT, rt.handle(protocol.OUTPUT)}}
	command := rt.launch_command(execution(), grants[:], words[0], ..words[1:count])
	// Boot lookup never depends on an available package volume. Only
	// a failed lookup leaves the original preparation ticket usable.
	if command.child == abi.NOT_FOUND && !workspace && operation.ticket > 0 {
		if prepare := rt.handle(protocol.PREPARE_APP); prepare > 0 {
			command.child = prepare_application(prepare, words[0])
			if command.child == 0 {
				command = rt.launch_command(execution(), grants[:], words[0], ..words[1:count])
			}
		}
	}
	finish_command(command, .Program)
}

history: History

@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	when abi.OFFLINE_KIT {
		if rt.program() == "power-off" {
			if control := rt.handle("shutdown"); control > 0 { rt.exit(int(menu_shutdown(control))) }
		}
	}
	when #config(RECOVERY_TEST, false) {
		if rt.program() == "late" { late_writer() }
		if rt.program() == "survivor" { survivor() }
		if rt.program() == "pressure" { pressure_worker() }
		if rt.program() == "busy" { print("running\r\n"); for {} }
		if rt.program() == "holder" { hold_pool() }
		if rt.program() == "park" {
			if gate := rt.handle("gate"); gate > 0 {
				if rt.wait_any([]int{gate}) <= 0 { rt.exit(1) }
				rt.exit(73)
			}
			rt.wait_any([]int{abi.SELF})
			rt.exit(1)
		}
		if rt.program() == "done" { rt.exit(0) }
		if rt.program() != "workspace" { check_shell_grants() }
	}
	current.size = copy(current.label[:], transmute([]u8)string("@home"))
	namespace, launcher, keyboard = rt.handle(fs.NAMESPACE), rt.handle(protocol.LAUNCHER), rt.handle(protocol.INPUT)
	workspace = rt.program() == "workspace"
	if workspace {
		launcher, keyboard = rt.handle("launch"), rt.handle("keyboard")
		foreground = rt.handle("foreground")
		if launcher < 0 || rt.handle("project") < 0 { rt.exit(abi.DENIED) }
		current.size = copy(current.label[:], transmute([]u8)string("@project"))
	} else if start := rt.handle(protocol.SHELL_BINDING); start > 0 {
		foreground = rt.start_foreground(start)
		rt.close(start)
		if foreground < 0 { rt.exit(1) }
	}
	line_editor = rt.handle("line") if workspace else rt.handle(protocol.LINE_EDITOR)
	command_launcher = launcher
	if foreground > 0 {
		command_launcher = rt.handle("commands" if workspace else protocol.COMMANDS)
		if command_launcher <= 0 { rt.exit(abi.DENIED) }
		activate()
	}
	if keyboard < 0 { rt.exit(abi.DENIED) }
	current.root = resolve(string(current.label[1:current.size]))
	current.dir = current.root
	editor := rt.handle(protocol.TERMINAL_EDITOR)
	print("Zosimos v0.1\r\n")
	draft_notice()
	buf: [LINE_LIMIT]u8
	last_cr := false
	for {
		print(PROMPT)
		length, cursor := 0, 0
		browse: Recall
		error: string
		for {
			c, status := rt.read_byte(keyboard)
			if status != 0 { rt.exit(1) }
			if last_cr && c == '\n' { last_cr = false; continue }
			last_cr = c == '\r'
			if c == '\r' || c == '\n' {
				print("\r\n")
				break
			}
			if error != "" { continue }
			if line_editor > 0 {
				rc: int
				if c == protocol.KEY_CTRL_Q || c == protocol.KEY_CTRL_R || c == protocol.KEY_CTRL_S ||
				   c == protocol.KEY_SAVE_AS || c == protocol.KEY_ESCAPE { continue }
				if c == protocol.KEY_TAB {
					if !complete_line(&buf, &length, &cursor) { continue }
					rc = rt.replace_line(line_editor, buf[:length], cursor)
				} else if c == protocol.KEY_UP || c == protocol.KEY_DOWN {
					if !recall(&history, &browse, c, &buf, &length, &cursor) { continue }
					rc = rt.replace_line(line_editor, buf[:length], cursor)
				} else {
					rc = rt.edit_line(line_editor, buf[:], &length, &cursor, c)
				}
				switch rc {
				case 0:
				case abi.NO_SPACE: error = LINE_TOO_LONG
				case abi.INVALID: error = BAD_INPUT
				case: rt.exit(1)
				}
			} else if c == 8 || c == 127 {
				if length > 0 {
					length -= 1
					if editor == abi.NOT_FOUND {
						print("\b \b") // Serial console.
					} else if rt.terminal_edit(editor, .Erase_Previous) != 0 {
						rt.exit(1)
					}
				}
			} else if c < 32 || c >= 127 {
				error = BAD_INPUT
			} else if length == len(buf) {
				error = LINE_TOO_LONG
			} else {
				buf[length] = c
				print(string(buf[length:length+1]))
				length += 1
			}
		}
		if error != "" { print(error); continue }
		if line_editor > 0 { remember(&history, buf[:length]) }
		run(buf[:length])
	}
}
