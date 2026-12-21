package protocol

// Init grants SHELL_START only to this terminal's supervised shell.
SHELL_START :: 27
SHELL_LIFETIME :: 28
INPUT_TARGET :: 30
INPUT_TARGET_VERSION :: 2
SHELL_BINDING :: "os.shell.start"
FOREGROUND_VERSION :: 5

// A distinct handle-reply method binds a controller to its context.
// Allow room for the current 32-task image. The session revokes a
// method and all its copies before reusing its slot.
FOREGROUND :: 0x100
MAX_JOBS :: 32

is_foreground :: proc "contextless" (method: u64) -> bool {
	return method >= FOREGROUND && method < FOREGROUND + MAX_JOBS
}

// Workspace and Editor suspend the caller and return a child controller.
// Begin starts that job. Resume and Recover retire all younger jobs.
// Each activation returns READ first, then LINE_EDIT on a Line request.
Foreground_Request :: enum u8 { Begin, Recover, Line, Clear, Workspace, Editor, Resume, Restart, Track, Rotate, Draft, Draft_Admin, Restore }
Input_Target :: enum u8 { Pause, Start, Recover, Refresh }
