#+build !freestanding
package shell

import "core:testing"
import "os:abi"
import fs "os:storage"

@(test)
parse_errors_identify_the_unfinished_construct :: proc(t: ^testing.T) {
	for c in ([]struct { text: string, issue: Parse_Error }{
		{"echo 'unfinished", .Single_Quote},
		{"echo \"unfinished", .Double_Quote},
		{"echo unfinished\\", .Escape},
		{"echo \"unfinished\\", .Escape},
		{"echo 'unfinished\\", .Single_Quote},
		{"echo '' \"\" \\\\ 'a\\' \"\\\"\"", .None},
	}) {
		buf: [LINE_LIMIT]u8
		n := copy(buf[:], transmute([]u8)c.text)
		words: Words
		count, issue := split(buf[:n], &words)
		testing.expect_value(t, issue, c.issue)
		testing.expect(t, (count == 0) == (issue != .None))
		testing.expect(t, (parse_message(issue) == "") == (issue == .None))
	}
}

@(test)
diagnostics_fit_a_grid_row_and_distinguish_launch_from_lookup :: proc(t: ^testing.T) {
	for s in ([]string{LINE_TOO_LONG, BAD_INPUT, parse_message(.Single_Quote), parse_message(.Double_Quote),
	                   parse_message(.Escape), parse_message(.Too_Many)}) {
		testing.expect(t, len(s) > 2 && len(s)-2 < 44 && s[len(s)-2:] == "\r\n")
	}
	for rc in ([]int{abi.INVALID, abi.NOT_FOUND, abi.DENIED, abi.BAD_IMAGE, abi.NO_SPACE, abi.CLOSED,
	                 abi.BUSY, abi.WOULD_BLOCK, abi.DEADLOCK, -100}) {
		for role in Command_Role {
			s := launch_message(rc, role)
			testing.expect(t, len(s) > 2 && len(s)-2 < 44 && s[len(s)-2:] == "\r\n")
			testing.expect(t, s != fs.error_text(rc) && s != storage_hint(rc))
		}
	}
	testing.expect(t, launch_message(abi.NOT_FOUND, .Program) != launch_message(abi.NOT_FOUND, .Files))
	testing.expect(t, launch_message(abi.NOT_FOUND, .Workspace) != launch_message(abi.NOT_FOUND, .Files))
	for rc in ([]int{abi.INVALID, abi.NOT_FOUND, abi.DENIED, abi.CLOSED, abi.NO_SPACE, abi.BUSY,
	                 fs.OFFLINE, fs.RESTART_LIMIT, fs.CONFLICT, fs.WRONG_TYPE, fs.EXISTS, fs.NOT_EMPTY, fs.IO, fs.CORRUPT}) {
		hint := storage_hint(rc)
		testing.expect(t, len(hint) > 0 && len(hint) < 44)
	}
	testing.expect(t, storage_hint(fs.UNCERTAIN) == "")
}
