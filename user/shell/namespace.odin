package shell

import "os:abi"
import "os:protocol"
import fs "os:storage"
import rt "os:native"

print_number :: proc "contextless" (value: u64) {
	buf: [20]u8
	size := len(buf)
	n := value
	for {
		size -= 1
		buf[size] = '0' + u8(n%10)
		n /= 10
		if n == 0 { break }
	}
	print(string(buf[size:]))
}

show_volume :: proc "contextless" (root: int) {
	h, rc := fs.capabilities(root, operation.ticket)
	if rc != 0 || h.id >= len(fs.TRANSPORT) {
		print(" offline")
		return
	}
	print(" persistent " if h.durable == 1 else " volatile ")
	print(fs.TRANSPORT[h.id])
	print(" volume ")
	print_number(h.volume)
	print(" free ")
	print_number(h.offset)
	print("/")
	print_number(h.length)
	print(" blocks")
	if h.writable == 0 { print(" read-only") }
}

WORKSPACE_NAMES := [4]string{"project", "source", "output", "temporary"}

open_workspace :: proc "contextless" (paths: []string) -> int {
	if len(paths) != 1 && len(paths) != 4 { return abi.INVALID }
	grants := [8]rt.Grant{{"keyboard", keyboard}, {"launch", launcher},
	                     {protocol.OUTPUT, rt.handle(protocol.OUTPUT)}, {}, {}, {}, {}, {}}
	defer {
		for g in grants[3:3+len(paths)] { if g.handle > 0 { rt.close(g.handle) } }
	}
	for arg, i in paths {
		p: Path
		if !command_path(&p, arg) { return 0 }
		dir := walk(&p, verify=true)
		if dir < 0 { return dir }
		if WORKSPACE_NAMES[i] == "source" {
			read_only := open_object(dir, .View)
			rt.close(dir)
			if read_only < 0 { return read_only }
			dir = read_only
		}
		grants[3+i] = {WORKSPACE_NAMES[i], dir}
	}
	n := 3+len(paths)
	if foreground > 0 {
		grants[n] = {"commands", command_launcher}
		n += 1
	} else if line_editor > 0 {
		grants[n] = {"line", line_editor}
		n += 1
	}
	// The workspace will control its own operations on this same slot.
	if end_operation() {
		activate(.Restart)
		print("Command cancelled before launch.\r\n")
		return 0
	}
	command := launch_interactive(.Workspace, grants[:n], "workspace")
	finish_command(command, .Workspace)
	return 0
}

usage :: proc "contextless" (name: string) -> (bool, int) {
	print(command_help(name, namespace > 0, workspace, line_editor > 0))
	return true, 0
}

// Place each alias beside a root so even six 31-byte aliases and all
// six standard names fit on the grid. A workspace sees only its grants.
list_roots :: proc "contextless" () {
	names := WORKSPACE_NAMES[:] if workspace else fs.NAMES[:]
	padding := "          "
	for &a, i in aliases {
		root := ""
		if i < len(names) && (!workspace || rt.handle(names[i]) > 0) { root = names[i] }
		if root != "" { print("@"); print(root) }
		if a.handle > 0 {
			if root != "" { print(padding[min(len(root), len(padding)-1):]) }
			print("@"); print(string(a.name[:a.size]))
		}
		if root != "" || a.handle > 0 { print("\r\n") }
	}
}

storage_command :: proc "contextless" (words: []string) -> (bool, int) {
	cmd := words[0]
	// Report syntax before opening a path or starting an interactive handoff.
	switch cmd {
	case "storage":
		if len(words) > 1 && !workspace && rt.handle(protocol.CHOICE) > 0 {
			if len(words) == 2 && words[1] == "use" { return true, choose_disk() }
			cancel := len(words) == 3 && words[2] == KEEP_CANCEL
			if words[1] == "keep" && (len(words) == 2 || cancel) { return true, keep_command(cancel) }
		}
		if len(words) != 1 { return usage(cmd) }
	case "pwd", "collections": if len(words) != 1 { return usage(cmd) }
	case "ls":
		if len(words) > 2 { return usage(cmd) }
		if len(words) == 2 && words[1] == "@" { list_roots(); return true, 0 }
	case "open":
		if len(words) != 4 || words[2] != "with" || !protocol.valid_selector(words[3]) { return usage(cmd) }
	case "apps", "install":
		if workspace { return true, abi.DENIED }
		manager := rt.handle(fs.INSTALL_ACCESS)
		if manager <= 0 { return true, fs.OFFLINE }
		if cmd == "apps" {
			if len(words) == 3 && (words[1] == "--remove" || words[1] == "--remove-id") {
				if words[2] == "" || words[1] == "--remove-id" && parse_id(words[2]) == 0 { return usage(cmd) }
				remove := rt.handle(fs.UNINSTALL_ACCESS)
				if remove <= 0 { return true, abi.DENIED }
				grants := [2]rt.Grant{{protocol.OUTPUT, rt.handle(protocol.OUTPUT)}, {"uninstaller", remove}}
				command := rt.launch_command(execution(), grants[:], "appstage", words[1], words[2])
				finish_command(command, .Program)
				return true, 0
			}
			if len(words) > 2 || len(words) == 2 && words[1] != "--prune" { return usage(cmd) }
			rt.message()^ = {op=fs.INSTALL_RESOLVE}
			root := rt.invoke(abi.SYS_CALL, manager, 0, abi.REPLY_HANDLE)
			if root <= 0 { return true, root }
			action := fs.Action.Prune_Access if len(words) == 2 else fs.Action.Inventory
			handle := open_object(root, action)
			rt.close(root)
			if handle < 0 { return true, handle }
			label := "prune" if len(words) == 2 else "inventory"
			grants := [2]rt.Grant{{protocol.OUTPUT, rt.handle(protocol.OUTPUT)}, {label, handle}}
			command := rt.launch_command(execution(), grants[:], "appstage")
			rt.close(handle)
			finish_command(command, .Program)
			return true, 0
		}
		if len(words) != 2 && (len(words) != 3 || words[2] != "--replace") { return usage(cmd) }
	case "stage":
		if workspace { return true, abi.DENIED }
		if rt.handle(fs.STAGE_ACCESS) <= 0 { return true, fs.OFFLINE }
		if len(words) != 2 { return usage(cmd) }
	case "cd", "read", "edit", "remove", "mkdir", "info":
		if len(words) != 2 { return usage(cmd) }
	case "bind", "copy", "move", "write":
		if len(words) != 3 { return usage(cmd) }
	case "workspace":
		if len(words) != 2 && len(words) != 5 { return usage(cmd) }
	case: return false, 0
	}
	if cmd == "bind" { return true, bind(words[1], words[2]) }
	if cmd == "workspace" { return true, open_workspace(words[1:]) }
	if cmd == "pwd" { return true, print_directory() }
	if cmd == "collections" || cmd == "storage" {
		for &a in aliases {
			if a.handle > 0 {
				print("@")
				print(string(a.name[:a.size]))
				if cmd == "storage" { show_volume(a.handle) }
				print("\r\n")
			}
		}
		if workspace {
			for key in WORKSPACE_NAMES {
				root := rt.handle(key)
				if root < 0 { continue }
				print("@")
				print(key)
				if cmd == "storage" { show_volume(root) }
				print("\r\n")
			}
			return true, 0
		}
		for key in fs.NAMES {
			root := resolve(key)
			if root <= 0 {
				print("@")
				print(key)
				print(" restart limit reached\r\n" if root == fs.RESTART_LIMIT else " offline\r\n")
				continue
			}
			defer rt.close(root)
			print("@"); print(key)
			if cmd == "storage" { show_volume(root) }
			print("\r\n")
		}
		if cmd == "storage" { choice_hint() }
		return true, 0
	}
	path: Path
	arg := "." if len(words) == 1 else words[1]
	if !command_path(&path, arg) { return true, 0 }
	if cmd == "cd" { return true, change_directory(&path) }
	target := arg
	if cmd != "ls" {
		target = pop(&path)
		if target == "" { return true, abi.DENIED }
	}
	dir := walk(&path)
	if dir < 0 { return true, dir }
	defer { if dir > 0 { rt.close(dir) } }
	handle := 0
	destination := 0
	second: Path
	other := ""
	args := [3]string{cmd, "", ""}
	grants := [4]rt.Grant{{protocol.OUTPUT, rt.handle(protocol.OUTPUT)}, {"object", 0}, {}, {}}
	n := 2
	switch cmd {
	case "ls": handle = open_object(dir, .List)
	case "open", "stage", "install": handle = open_object(dir, .Open, target)
	case "mkdir":
		handle = fs.prepare_create(dir, target, true, operation.ticket)
		grants[1].name = "creation"
	case "info": handle = open_object(dir, .Inspect, target)
	case "read", "write", "edit":
		handle = open_object(dir, .Open, target, cmd != "read")
		if handle == abi.NOT_FOUND && cmd != "read" {
			handle = fs.prepare_create(dir, target, false, operation.ticket)
			grants[1].name = "creation"
		}
		if cmd == "write" { args[1] = words[2] }
	case "remove":
		handle = open_object(dir, .Manage)
		destination = open_object(dir, .Inspect, target)
		grants[2] = {"entry", destination}
		n = 3
	case "move", "copy":
		local_move := false
		if !command_path(&second, words[2]) { return true, 0 }
		if len(words[2]) > 0 && words[2][len(words[2])-1] == '/' {
			other = target
		} else {
			other = pop(&second)
		}
		if other == "" { return true, abi.DENIED }
		destination = walk(&second)
		if destination < 0 { return true, destination }
		if cmd == "move" {
			same, rc := same_volume(dir, destination)
			if rc != 0 { rt.close(destination); return true, rc }
			local_move = same
		}
		n = 3
		if local_move {
			handle = open_object(dir, .Move_From, target, true)
			if handle > 0 {
				parent := destination
				destination = open_object(parent, .Move_To, other, true)
				rt.close(parent)
				grants[2] = {"move-to", destination}
			}
		} else {
			if cmd == "move" { args[0] = "relocate" }
			handle = open_object(dir, .Open, target)
			if handle == fs.WRONG_TYPE && cmd == "copy" {
				handle = open_object(dir, .Directory, target)
				if handle > 0 {
					inside, rc := inside_source(handle, destination)
					if inside || rc != 0 {
						rt.close(handle)
						rt.close(destination)
						if inside { print("Choose a destination outside the source.\r\n") }
						return true, rc
					}
				}
				grants[2] = {"destination", destination}
			} else if handle > 0 {
				// A single-file copier cannot inspect or modify siblings.
				parent := destination
				destination = fs.prepare_create(parent, other, false, operation.ticket)
				rt.close(parent)
				grants[2] = {"new-file", destination}
			}
			args[1] = other
		}
	}
	if handle < 0 || destination < 0 {
		if destination > 0 { rt.close(destination) }
		if handle > 0 { rt.close(handle) }
		return true, handle if handle < 0 else destination
	}
	grants[1].handle = handle
	command: rt.Command
	if cmd == "install" {
		rt.close(dir)
		dir = 0
		review := rt.mint_endpoint(fs.INSTALL_REVIEW, true)
		if review < 0 { rt.close(handle); return true, review }
		grants[2] = {fs.REVIEW_ACCESS, review}
		command = rt.launch_command(execution(), grants[:3], "appstage")
		rt.close(handle)
		rt.close(review)
		if command.child > 0 { serve_install(command.child) }
		if rt.revoke(fs.INSTALL_REVIEW) != 0 { rt.exit(1) }
		finish_command(command, .Program)
		return true, 0
	}
	if cmd == "stage" {
		rt.close(dir)
		dir = 0
		rt.message()^ = {op=fs.STAGE_RESOLVE}
		factory := rt.invoke(abi.SYS_CALL, rt.handle(fs.STAGE_ACCESS), 0, abi.REPLY_HANDLE)
		if factory <= 0 { rt.close(handle); return true, factory }
		stage := open_object(factory, .Prepare_Stage)
		rt.close(factory)
		if stage < 0 { rt.close(handle); return true, stage }
		grants[2] = {"stage", stage}
		command = rt.launch_command(execution(), grants[:3], "appstage")
		rt.close(handle)
		rt.close(stage)
		finish_command(command, .Program)
		return true, 0
	}
	if cmd == "open" {
		command = rt.read_document_command(execution(), grants[0].handle, handle, words[3])
		rt.close(handle)
		finish_command(command, .Program)
		return true, 0
	}
	if cmd == "edit" {
		rt.close(dir)
		dir = 0
		return true, run_editor(arg, grants[1])
	}
	command = rt.launch_command(execution(), grants[:n], "files", ..args[:2])
	rt.close(handle)
	if destination > 0 { rt.close(destination) }
	finish_command(command, .Files)
	return true, 0
}

// Only interactive launches change the reader. A normal command keeps
// the shell's pair and any input typed ahead for that same shell.
foreground: int

drop_pair :: proc "contextless" () {
	if keyboard > 0 { rt.close(keyboard) }
	if line_editor > 0 { rt.close(line_editor) }
	keyboard, line_editor = 0, 0
}

activate :: proc "contextless" (action: protocol.Foreground_Request = .Begin) {
	drop_pair()
	keyboard, line_editor = rt.foreground_pair(foreground, action)
	if keyboard <= 0 || line_editor <= 0 { rt.exit(1) }
}

Command_Role :: enum { Program, Workspace, Files, Editor }

// Workspace reserves slot zero for its controller (keyboard on serial).
// Keep the controller and original spelling in the launching shell.
launch_interactive :: proc "contextless" (role: Command_Role, grants: []rt.Grant, name: string, retained: ^int = nil, args: ..string) -> rt.Command {
	if foreground <= 0 {
		if role == .Workspace { return rt.launch_command(launcher, grants, name, ..args) }
		return launch_editor(grants, keyboard, line_editor, 0, name, ..args)
	}
	action: protocol.Foreground_Request = .Workspace if role == .Workspace else .Editor
	if role == .Editor && len(args) > 0 && args[0] == "recover" { action = .Restore }
	child := rt.foreground_grant(foreground, action)
	if child < 0 {
		// A rejected preflight leaves the current pair intact. If the
		// session already paused delivery, restart the inactive job.
		if rt.invoke(abi.SYS_ENDPOINT_INFO, keyboard) == abi.CLOSED { activate() }
		return {child=child}
	}
	defer {
		if retained != nil { retained^ = child }
		else { rt.close(child) }
	}
	drop_pair()
	if role == .Workspace {
		grants[0] = {"foreground", child}
		return rt.launch_command(launcher, grants, name, ..args)
	}
	input, line := rt.foreground_pair(child)
	if input < 0 { return {child=input} }
	defer rt.close(input)
	defer rt.close(line)
	draft: int
	if retained != nil {
		draft = rt.foreground_grant(child, .Draft)
		if draft <= 0 { return {child=draft} }
	}
	defer { if draft > 0 { rt.close(draft) } }
	return launch_editor(grants, input, line, draft, name, ..args)
}

launch_editor :: proc "contextless" (base: []rt.Grant, input, line, draft: int, name: string, args: ..string) -> rt.Command {
	grants: [abi.MAX_OFFERS]rt.Grant
	if len(base)+2+int(draft > 0) > len(grants) { return {child=abi.INVALID} }
	n := copy(grants[:], base)
	if draft > 0 { grants[n] = {protocol.DRAFT_HANDLE, draft}; n += 1 }
	grants[n] = {"keyboard", input}
	n += 1
	if line > 0 { grants[n] = {"line", line}; n += 1 }
	return rt.launch_command(execution(), grants[:n], name, ..args)
}

finish_command :: proc "contextless" (command: rt.Command, role: Command_Role) {
	interactive := foreground > 0 && keyboard == 0
	result, rc := rt.wait_command(command)
	cancelled := end_operation(command.child != abi.CLOSED)
	stopped := cancelled || rc == 0 && result.kind == .Terminated
	unexpected := command.child > 0 && !stopped && (rc != 0 || result.kind != .Exited || result.exit_code != 0)
	if interactive && role == .Program {
		// Only the trusted shell read the confirmation. The worker never
		// owned input, even if it failed after the review.
		activate(.Resume)
		if stopped { print("\r\n") }
	} else if interactive {
		// The terminal tears down the child branch even on a failed
		// launch. Resume the existing parent with fresh interactive rights.
		activate(.Recover if unexpected else .Resume)
		if unexpected || stopped { print("\r\n") } // Keep the error off the departed command line.
	} else if stopped && foreground > 0 {
		activate(.Restart)
	}
	// Only a completed file tool reports storage status in its exit code.
	// A failed launch or wait here can have the same numeric value.
	if cancelled {
		print("Command cancelled before launch.\r\n")
	} else if command.child < 0 {
		if required := protocol.abi_requirement(command.child); required != 0 && role == .Program {
			buf: protocol.ABI_Message
			print(protocol.abi_message(&buf,required,true))
			print("\r\n")
		} else {
			print(launch_message(command.child, role))
		}
	} else if rc != 0 || result.kind == .None {
		print("Status unknown. Check before retrying.\r\n")
	} else if stopped {
		print("Command stopped. Check for changes.\r\n")
	} else if result.kind == .Faulted {
		print("Command faulted. Check for changes.\r\n")
	} else if result.exit_code != 0 {
		if (role == .Files || role == .Editor) && result.exit_code < 0 {
			report_storage(result.exit_code)
		} else {
			report_exit(result.exit_code)
		}
	}
	if interactive && role != .Program && (unexpected || stopped) { draft_notice() }
	if interactive && role != .Program && unexpected { print("Press Ctrl+] to resume input.\r\n") }
}

namespace, launcher, command_launcher, keyboard, line_editor: int
workspace: bool
Alias :: struct {
	name: [31]u8,
	size, handle: int,
}
aliases: [6]Alias

resolve :: proc "contextless" (key: string) -> int {
	for &a in aliases {
		if a.handle > 0 && key == string(a.name[:a.size]) { return rt.duplicate(a.handle) }
	}
	if workspace {
		for name in WORKSPACE_NAMES {
			if key == name {
				h := rt.handle(name)
				if h < 0 { return h }
				return rt.duplicate(h)
			}
		}
		return abi.NOT_FOUND
	}
	if namespace < 0 || len(key) > 31 { return abi.NOT_FOUND }
	m := rt.message()
	m.op, m.length = fs.RESOLVE, u64(len(key))
	copy(m.bytes[:], transmute([]u8)key)
	return rt.invoke(abi.SYS_CALL, namespace, 0, abi.REPLY_HANDLE)
}

bind :: proc "contextless" (key, path: string) -> int {
	if len(key) < 2 || key[0] != '@' || len(key) > 32 || !fs.valid_name(key[1:]) {
		print("Use @ followed by a name of 1 to 31 bytes.\r\n")
		return 0
	}
	for name in fs.NAMES { if key[1:] == name { return fs.EXISTS } }
	for name in WORKSPACE_NAMES { if key[1:] == name { return fs.EXISTS } }
	for &a in aliases { if a.handle > 0 && string(a.name[:a.size]) == key[1:] { return fs.EXISTS } }
	for &a in aliases {
		if a.handle != 0 { continue }
		p: Path
		if !command_path(&p, path) { return 0 }
		h := walk(&p, verify=true)
		if h < 0 { return h }
		a.size = copy(a.name[:], transmute([]u8)key[1:])
		a.handle = h
		return 0
	}
	return abi.NO_SPACE
}
