package shell

import "os:abi"
import "os:protocol"
import fs "os:storage"

LINE_TOO_LONG :: "Line too long. Use up to 256 characters.\r\n"
BAD_INPUT :: "Unsupported input. Use printable ASCII.\r\n"

parse_message :: proc "contextless" (issue: Parse_Error) -> string {
	switch issue {
	case .None: return ""
	case .Single_Quote: return "Close the single quote with '.\r\n"
	case .Double_Quote: return "Close the double quote with \".\r\n"
	case .Escape: return "Trailing backslash. Use \\\\ to write one.\r\n"
	case .Too_Many: return "Too many words. Split the command.\r\n"
	}
	return ""
}

// A private selector and a missing selector get the same response.
// Never repeat arguments or suggest names outside the public help set.
launch_message :: proc "contextless" (rc: int, role: Command_Role) -> string {
	switch rc {
	case protocol.DRAFT_BLOCKED: return "Draft pending. Use edit in its shell.\r\n"
	case fs.NEWER_APP: return "App needs a newer Zosimos.\r\n"
	case fs.RECORDED_WINDOW: return "Recorded window v1 unavailable.\r\nUse a paired kit with window v1.\r\n"
	case protocol.LOAD_DESKTOP: return "Open this app from the desktop.\r\n"
	case protocol.LOAD_FAILED: return "App failed verification. Check apps.\r\n"
	case protocol.LOAD_OFFLINE: return "App storage unavailable. Check storage.\r\n"
	case protocol.LOAD_CHANGED: return "App changed. Check apps and try again.\r\n"
	case protocol.UNSUPPORTED_ACTION: return "Choose an app that reads documents.\r\n"
	case abi.NOT_FOUND:
		switch role {
		case .Program: return "Unknown command. Type help for a list.\r\n"
		case .Workspace: return "Workspace unavailable. Check boot image.\r\n"
		case .Editor, .Files: return "File tool unavailable. Check boot image.\r\n"
		}
	case abi.NO_SPACE: return "Cannot start. Wait for a program to exit.\r\n"
	case abi.BUSY, abi.WOULD_BLOCK: return "Launcher busy. Try again later.\r\n"
	case abi.BAD_IMAGE: return "Invalid program. Check the boot image.\r\n"
	case abi.DENIED: return "Launch denied. Check command permissions.\r\n"
	case abi.INVALID: return "Invalid launch. Check name and arguments.\r\n"
	case abi.CLOSED: return "Launch access lost. Use another shell.\r\n"
	case abi.DEADLOCK: return "Circular launch wait. Check dependencies.\r\n"
	}
	return "Cannot start. Check the program and grants.\r\n"
}

storage_hint :: proc "contextless" (rc: int) -> string {
	switch rc {
	case abi.NOT_FOUND: return "Check names with ls or collections."
	case abi.INVALID: return "Check names and syntax with help."
	case abi.DENIED: return "Check access or choose another path."
	case fs.RESTART_LIMIT: return "Use storage to find another volume."
	case abi.CLOSED, fs.OFFLINE: return "Check available volumes with storage."
	case abi.NO_SPACE: return "Check size limits and free space."
	case abi.BUSY: return "Wait for the operation to finish."
	case fs.WRONG_TYPE: return "Use info to check the entry type."
	case fs.EXISTS: return "Choose an unused name."
	case fs.NOT_EMPTY: return "Use ls to check the directory first."
	case fs.CONFLICT: return "Read the latest version before retrying."
	case fs.NEWER_APP: return "Use a newer Zosimos to manage apps."
	case fs.NO_PREVIOUS: return "Use install with a verified package."
	case fs.CORRUPT: return "Stop writes and check the volume offline."
	case fs.MOVE_UNCERTAIN: return "Use ls and info before retrying."
	case fs.UNCERTAIN: return "" // The provider already advises reopening.
	}
	return "Check the volume before retrying."
}

report_storage :: proc "contextless" (rc: int) {
	if rc == fs.AT_ROOT { print(ROOT_MESSAGE); return }
	if rc == abi.CLOSED {
		print("Directory or provider unavailable.\r\n")
		print("Use collections, then cd @name.\r\n")
		return
	}
	print(fs.error_text(rc))
	print("\r\n")
	if hint := storage_hint(rc); hint != "" { print(hint); print("\r\n") }
}
