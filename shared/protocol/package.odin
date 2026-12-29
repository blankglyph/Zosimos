package protocol

import "os:abi"

// The v1 comparison writer understands one execution-only qualifier.
// It carries no additional rights or references. Never turn an arbitrary
// request into an output-only package by masking off unfamiliar bits.
OUTPUT_REQUEST :: 1
QUALIFIED_OUTPUT :: 0x4000_0001
QUALIFIED_WRITER :: #config(QUALIFIED_WRITER, false)

// Complete v2 declarations. All three have the same durable reference
// graph as v1. None identifies (or grants access to) a document.
WINDOW_REQUEST :: 0x0001_0002
WINDOW_READ    :: 0x0001_0006
WINDOW_EDIT    :: 0x0001_000e
// The qualified-output comparison remains a preservation-only reader
// for v2. Its only executable extension is the original v1 qualifier.
WINDOW_WRITER  :: !QUALIFIED_WRITER && (ODIN_OS != .Freestanding || abi.OFFLINE_KIT)

request_text :: proc "contextless" (request: u32) -> string {
	switch request {
	case OUTPUT_REQUEST, QUALIFIED_OUTPUT: return "os.output only"
	case WINDOW_REQUEST: return "window v1 only"
	case WINDOW_READ: return "window v1, read selected file"
	case WINDOW_EDIT: return "window v1, edit selected file"
	}
	return "unsupported request"
}

// The v2 kit must be able to enter and display the entire selector
// on its trusted launch and stop lines. No normalization or prefix match.
WINDOW_NAME :: 32
window_selector :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 || len(name) > WINDOW_NAME { return false }
	for b in transmute([]u8)name { if b < 33 || b > 126 { return false } }
	return true
}

window_request :: proc "contextless" (request: u32) -> bool {
	return request == WINDOW_REQUEST || request == WINDOW_READ || request == WINDOW_EDIT
}

preservable_request :: proc "contextless" (request: u32) -> bool {
	return request == OUTPUT_REQUEST || request == QUALIFIED_OUTPUT || window_request(request)
}

executable_request :: proc "contextless" (request: u32) -> bool {
	return request == OUTPUT_REQUEST || QUALIFIED_WRITER && request == QUALIFIED_OUTPUT ||
	       WINDOW_WRITER && window_request(request)
}
