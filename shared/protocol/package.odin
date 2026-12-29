package protocol

// The v1 comparison writer understands one execution-only qualifier.
// It carries no additional rights or references. Never turn an arbitrary
// request into an output-only package by masking off unfamiliar bits.
OUTPUT_REQUEST :: 1
QUALIFIED_OUTPUT :: 0x4000_0001
QUALIFIED_WRITER :: #config(QUALIFIED_WRITER, false)

preservable_request :: proc "contextless" (request: u32) -> bool {
	return request == OUTPUT_REQUEST || request == QUALIFIED_OUTPUT
}

executable_request :: proc "contextless" (request: u32) -> bool {
	return request == OUTPUT_REQUEST || QUALIFIED_WRITER && request == QUALIFIED_OUTPUT
}
