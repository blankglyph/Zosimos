package shell

import rt "os:native"
import fs "os:storage"

// Fit the index, even in a workspace, and a fresh prompt on the 44x8
// grid. Describe only facilities available to this shell.
show_help :: proc "contextless" (args: []string) {
	if len(args) > 1 { print("Try help or help followed by one name.\r\n"); return }
	if len(args) == 1 {
		print(command_help(args[0], namespace > 0, workspace, line_editor > 0))
		return
	}
	print("help [command]   show usage\r\necho [words]     print words\r\n")
	if namespace > 0 || workspace {
		print("ls @  collections  storage  bind  workspace\r\npwd  cd  ls  mkdir  info  read  write")
		if !workspace && rt.handle(fs.INSTALL_ACCESS) > 0 {
			print("  edit\r\ncopy move remove open  stage install apps")
		} else { print("\r\nedit  copy  move  remove  open") }
		print("\r\n")
	}
	if !workspace && foreground > 0 { print("ps  stop ID      shutdown  reboot\r\n") }
	if workspace { print("exit             return to parent shell\r\n") }
	if line_editor > 0 { print("clear  clear screen    help keys  editing\r\n") }
}

// Help and completion share the visible command set. A literal argument
// (including write's document contents) never prompts directory access.
Operand :: enum { Literal, Command, Topic, Directory, Path, Installed }
Command_Spec :: struct {
	name: string,
	scope: enum { Core, Grid, Desktop, Storage, Workspace, Personal },
	operands: [4]Operand,
	help: string,
}

commands := [?]Command_Spec{
	{"help", .Core, {0=.Topic}, "help [command]\r\nTry help echo or help keys.\r\n"},
	{"echo", .Core, {}, "echo [words]\r\nUse quotes to keep spaces in one word.\r\n"},
	{"ps", .Desktop, {}, "ps\r\nList running commands in both terminals.\r\n"},
	{"stop", .Desktop, {}, "stop ID\r\nUse ps to find a command ID.\r\nCheck for changes after stopping.\r\n"},
	{"shutdown", .Desktop, {}, "shutdown\r\nFlush storage and power off the guest.\r\nTemporary files will be lost.\r\n"},
	{"reboot", .Desktop, {}, "reboot\r\nFlush storage and restart the guest.\r\nTemporary files will be lost.\r\n"},
	{"clear", .Grid, {}, "clear\r\nClear this screen. Keep command history.\r\n"},
	{"collections", .Storage, {}, "collections\r\nList @names and show offline collections.\r\n"},
	{"storage", .Storage, {}, "storage\r\nShow volume types and free space.\r\nstorage use\r\nChoose a disk startup did not recognize.\r\nstorage keep [--cancel]\r\nOpen it at every start, or undo that.\r\n"},
	{"bind", .Storage, {1=.Directory}, "bind @name path\r\nGive a directory a name in this shell.\r\n"},
	{"workspace", .Storage, {.Directory, .Directory, .Directory, .Directory}, "workspace project [source output temp]\r\nSupply one or four directories.\r\nUse exit to return to this shell.\r\n"},
	{"pwd", .Storage, {}, "pwd\r\nShow the current directory.\r\n"},
	{"cd", .Storage, {0=.Directory}, "cd path\r\nChange directory. Use .. to go up.\r\n"},
	{"ls", .Storage, {0=.Directory}, "ls [path]\r\nList a directory.\r\nls @   list collections and aliases.\r\n"},
	{"mkdir", .Storage, {0=.Directory}, "mkdir path\r\nCreate a directory.\r\n"},
	{"info", .Storage, {0=.Path}, "info path\r\nShow details about an entry.\r\n"},
	{"install", .Personal, {0=.Path}, "install path [--replace]\r\nRegister a personal app on disk.\r\nReview changed builds before approval.\r\n--replace also requires confirmation.\r\n"},
	{"apps", .Personal, {}, "apps   list personal apps and builds\r\napps --restore command   previous build\r\napps --restore-id ID   for hidden names\r\napps --remove command\r\napps --remove-id ID   for hidden names\r\nBoth keep your documents.\r\napps --prune   free unused builds\r\n"},
	{"stage", .Personal, {0=.Path}, "stage path\r\nCheck and seal a private package copy.\r\nRequires persistent storage. No install.\r\n"},
	{"open", .Storage, {0=.Path}, "open path with app\r\nGive the app read-only access to one file.\r\nTry open note with files\r\nTry open demo.pkg with appcheck\r\n"},
	{"read", .Storage, {0=.Path}, "read path\r\nPrint the contents of a document.\r\n"},
	{"write", .Storage, {0=.Path}, "write path \"text\"\r\nCreate or replace a document.\r\n"},
	{"edit", .Storage, {0=.Path}, "edit path\r\nArrows move. Enter splits a line.\r\nBackspace or Delete joins lines.\r\nCtrl+S saves and keeps editing.\r\nCtrl+Shift+S or Ctrl+K saves a new copy.\r\nCtrl+R reloads. Ctrl+Q for quit options.\r\n"},
	{"copy", .Storage, {0=.Path, 1=.Path}, "copy source destination\r\nEnd the destination with / for a folder.\r\n"},
	{"move", .Storage, {0=.Path, 1=.Path}, "move source destination\r\nOn one volume, move the same document.\r\nAcross volumes, copy and keep the source.\r\nRename folders within their parent only.\r\n"},
	{"remove", .Storage, {0=.Path}, "remove path\r\nDelete a document or empty directory.\r\n"},
	{"exit", .Workspace, {}, "exit\r\nReturn to the parent shell.\r\n"},
}

available :: proc "contextless" (spec: ^Command_Spec, collections, nested, grid: bool) -> bool {
	switch spec.scope {
	case .Core: return true
	case .Grid: return grid
	case .Desktop: return grid && !nested
	case .Storage: return collections || nested
	case .Personal: return collections && !nested
	case .Workspace: return nested
	}
	return false
}

command_help :: proc "contextless" (name: string, collections, nested, grid: bool) -> string {
	if name == "keys" {
		if grid {
			return "Left/Right move. Home/End jump.\r\nBackspace erases left. Delete erases right.\r\nUp recalls. Down past newest shows draft.\r\nTab completes. Enter runs. Ctrl+C stops.\r\nCtrl+Enter opens. Ctrl+W closes a window.\r\nHold Ctrl and tap ] to switch focus.\r\n"
		}
		return "Backspace/Delete erase the last character.\r\nEnter runs the displayed command.\r\n"
	}
	for &spec in commands {
		if spec.name == name && available(&spec, collections, nested, grid) {
			if grid && name == "edit" {
				return "edit path   edit alone recovers a draft\r\nArrows move. Enter splits. Del joins.\r\nCtrl+S saves and keeps editing.\r\nCtrl+Shift+S or Ctrl+K saves a new copy.\r\nCtrl+R reloads. Ctrl+Q for quit options.\r\nedit discard draft   forget a stopped edit\r\n"
			}
			return spec.help
		}
	}
	return "No help for that name. Try help.\r\n"
}
