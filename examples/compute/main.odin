package compute

import "os:abi"
import rt "os:native"
import "os:protocol"

// Always finite, about five seconds on the reference TCG profile. Keep
// this in sync with tools/test_compute.py. Never raise it to win a race.
ROUNDS :: 2_200_000_000

// Stay in registers from the first round to the last. Without a call,
// system call or yield, only an interrupt can let another program run.
work :: #force_no_inline proc "contextless" (seed: u64) -> u64 {
	x := seed
	for _ in 0..<ROUNDS {
		x ~= x<<13
		x ~= x>>7
		x ~= x<<17
	}
	return x
}

emit :: proc "contextless" (s: string) {
	if n, status := rt.write(s); status != 0 || n != len(s) { rt.exit(3) }
}

// The run number seeds the work and appears in both lines. Output from
// one launch can never pass for another.
@(export)
user_main :: proc "c" () -> ! {
	if rt.startup().version != abi.VERSION { rt.exit(1) }
	for &grant in rt.startup().grants {
		if grant.length > 0 && string(grant.bytes[:grant.length]) != protocol.OUTPUT { rt.exit(2) }
	}
	storage: rt.Args
	args := rt.args(&storage)
	if len(args) != 1 || len(args[0]) != 1 || args[0][0] < '1' || args[0][0] > '9' {
		emit("Use compute RUN with a digit from 1 to 9.\r\n")
		rt.exit(4)
	}
	run := args[0][0]
	started: [20]u8
	copy(started[:], "Compute 0 started.\r\n")
	started[8] = run
	emit(string(started[:]))
	value := work(u64(run-'0'))
	finished: [37]u8
	copy(finished[:], "Compute 0 finished ")
	finished[8] = run
	digits := "0123456789abcdef"
	for i in 0..<16 { finished[19+i] = digits[(value>>uint(60-4*i))&15] }
	copy(finished[35:], "\r\n")
	emit(string(finished[:]))
	rt.exit(0)
}
