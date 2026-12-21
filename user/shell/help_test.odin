#+build !freestanding
package shell

import "core:testing"
import app "os:application"

@(test)
help_matches_shell_grants_and_fits_the_grid :: proc(t: ^testing.T) {
	for spec in commands { testing.expect(t, app.protected(spec.name)) }
	missing := command_help("absent", true, false, true)
	for name in ([]string{"stage", "install", "apps"}) {
		testing.expect(t, command_help(name, true, false, true) != missing)
		testing.expect(t, command_help(name, false, true, true) == missing)
	}
	for name in ([]string{"help", "keys", "echo", "clear", "collections", "storage", "bind", "workspace",
	                      "pwd", "cd", "ls", "mkdir", "info", "read", "open", "write", "edit", "copy",
	                      "move", "remove", "exit"}) {
		topic := command_help(name, false, true, true)
		testing.expect(t, topic != missing)
		testing.expect(t, (command_help(name, true, false, true) == missing) == (name == "exit"))
		public := name == "help" || name == "keys" || name == "echo"
		testing.expect(t, (command_help(name, false, false, false) != missing) == public)
		width, rows := 0, 0
		for c in transmute([]u8)topic {
			if c == '\n' { rows += 1; width = 0 }
			else if c != '\r' { width += 1; testing.expect(t, width < 44) }
		}
		testing.expect(t, width == 0 && rows <= 6)
	}
}

@(test)
process_control_scope_and_ids :: proc(t: ^testing.T) {
	missing := command_help("", true, false, true)
	for name in ([]string{"ps", "stop", "shutdown", "reboot"}) {
		testing.expect(t, command_help(name, true, false, true) != missing)
		testing.expect(t, command_help(name, false, true, true) == missing)
		testing.expect(t, command_help(name, true, false, false) == missing)
	}
	for id in ([]string{"", "0", "-1", "2a", "18446744073709551616", "18446744073709551617"}) {
		testing.expect_value(t, parse_id(id), 0)
	}
	testing.expect_value(t, parse_id("18446744073709551615"), max(u64))
}
