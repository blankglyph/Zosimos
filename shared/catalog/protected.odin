package catalog

// Reject fixed OS commands before staging. Registration must also check
// the active boot index and any installation conflicts at publication.
protected :: proc "contextless" (selector: string) -> bool {
	if boot_role(selector) { return true }
	switch selector {
	case "apps", "install", "stage", "appstage", "appcheck", "files", "echo", "workspace", "help", "ps", "stop", "clear", "shutdown", "reboot",
	     "collections", "storage", "bind", "pwd", "cd", "ls", "mkdir", "info",
	     "open", "read", "write", "edit", "copy", "move", "remove", "exit": return true
	}
	return false
}
