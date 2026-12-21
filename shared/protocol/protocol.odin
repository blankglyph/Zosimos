package protocol

// Only init assigns names under os. Slots are local to each task.
INPUT :: "os.input"
OUTPUT :: "os.output"
LAUNCHER :: "os.launcher"
SERIAL :: "os.serial"
CONSOLE_SETUP :: "os.console_setup"
STATS :: "os.frame_stats"

READ :: 1
WRITE :: 2
LAUNCH :: 3
CONSOLE_READY :: 4

MAX_WRITE :: 256
MAX_READ :: 256

// A one-byte READ always requests data. This distinct two-byte request
// (version, action) starts fresh input for the same reader.
FRESH_INPUT :: "\x01\x01"
