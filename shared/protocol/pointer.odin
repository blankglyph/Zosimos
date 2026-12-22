package protocol

// Internal driver endpoints. Only the session input owner may read.
POINTER :: "os.pointer"
POINTER_READ :: 1
// Diagnostic witness for a reply rejected after cancellation.
POINTER_LATE :: 2
// Fault-injection witness shared by both input drivers.
PROBE_READ_HELD :: 0x48454c44
