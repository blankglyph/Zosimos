package scrollbench

import "os:abi"
import rt "os:native"
import "os:protocol"

// The first seven rows let an external observer locate the terminal.
// Each subsequent number identifies one completed line of ordinary output.
WARM :: 7
NS_PER_SECOND :: 1_000_000_000
SCALE :: 1000 * NS_PER_SECOND

parse :: proc "contextless" (s: string) -> int {
	if len(s) > 6 { return 0 }
	n := 0
	for c in transmute([]u8)s {
		if c < '0' || c > '9' { return 0 }
		n = n*10 + int(c-'0')
	}
	return n
}

decimal :: proc "contextless" (dst: []u8, n: int) {
	value := n
	for i := len(dst)-1; i >= 0; i -= 1 {
		dst[i] = '0'+u8(value%10)
		value /= 10
	}
	if value != 0 { rt.exit(2) }
}

emit :: proc "contextless" (s: string) {
	n, rc := rt.write(s)
	if rc != 0 || n != len(s) { rt.exit(3) }
}

line :: proc "contextless" (id: int, late := false) {
	row: [44]u8
	decimal(row[:5], id)
	row[5] = 'x' if late else ' '
	for i in 6..<42 { row[i] = 'A'+u8((id-1+i)%26) }
	row[42], row[43] = '\r', '\n'
	emit(string(row[:]))
}

sleep_until :: proc "contextless" (due: int) {
	if rt.monotonic_ns() >= due { return }
	event, rc := rt.wait_until([]int{abi.SELF}, due)
	if rc != 0 || !event.expired { rt.exit(4) }
}

deadline :: proc "contextless" (slot, millihz: int) -> int {
	return slot*SCALE/millihz
}

// Invert the rounded-down deadline, including its exact nanosecond.
// Bound elapsed to the test interval before multiplying.
current_slot :: proc "contextless" (elapsed, millihz: int) -> int {
	return ((elapsed+1)*millihz-1)/SCALE
}

report :: proc "contextless" (label: string, value, width: int) {
	digits: [10]u8
	decimal(digits[:width], value)
	emit(label)
	emit(string(digits[:width]))
}

@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	if rt.startup().version != abi.VERSION { rt.exit(1) }
	for &grant in rt.startup().grants {
		if grant.length > 0 && string(grant.bytes[:grant.length]) != protocol.OUTPUT { rt.exit(1) }
	}
	storage: rt.Args
	args := rt.args(&storage)
	seconds, rate := 4, 60_000
	if len(args) >= 1 { seconds = parse(args[0]) }
	if len(args) >= 2 { rate = parse(args[1]) }
	if len(args) > 2 || seconds < 1 || seconds > 600 || rate < 50_000 || rate > 144_000 {
		emit("scrollbench [seconds] [millihertz]\r\n")
		rt.exit(1)
	}

	for id in 1..=WARM { line(id) }
	start := rt.monotonic_ns()+2*NS_PER_SECOND
	duration := seconds*NS_PER_SECOND
	total := (seconds*rate+999)/1000
	slot, sent, late, crossed, wake, cost := 0, 0, 0, 0, 0, 0
	for slot < total {
		due := deadline(slot, rate)
		sleep_until(start+due)
		at := rt.monotonic_ns()-start
		if at < due { rt.exit(4) }
		wake = max(wake, at-due)
		if at >= duration { break }
		// Skip expired slots. Never replay a backlog as a burst.
		slot = current_slot(at, rate)
		id := WARM+sent+1
		delayed := at-deadline(slot, rate) >= 1_000_000
		if delayed { late += 1 }
		line(id, delayed)
		done := rt.monotonic_ns()-start
		sent += 1
		slot += 1
		cost = max(cost, done-at)
		if done >= deadline(slot, rate) { crossed += 1 }
	}

	// Leave the final seven numbers undisturbed through the end of
	// sampling. Publish counters only through the normal output grant.
	sleep_until(start+duration+2*NS_PER_SECOND)
	report("sent ", sent, 5)
	report(" skipped ", total-sent, 5)
	report("\r\nlate 1ms ", late, 5)
	report(" crossed ", crossed, 5)
	report("\r\nmax us wake ", wake/1000, 10)
	report(" write ", cost/1000, 10)
	emit("\r\n")
	rt.exit(0)
}
