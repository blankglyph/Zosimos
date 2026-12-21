package spin

import "os:abi"
import rt "os:native"

report :: proc "contextless" (suffix: string) {
	buf: [32]u8
	storage: rt.Args
	args := rt.args(&storage)
	name := rt.program()
	if len(args) != 1 || len(name)+1+len(args[0])+len(suffix) > len(buf) { rt.exit(1) }
	n := copy(buf[:], transmute([]u8)name)
	buf[n] = ' '
	n += 1
	n += copy(buf[n:], transmute([]u8)args[0])
	n += copy(buf[n:], transmute([]u8)suffix)
	rt.write(string(buf[:n]))
}

@(export)
user_main :: proc "c" () -> ! {
	report(" started\r\n")
	// Do actual work between reads. A turn can now end on a timer
	// interrupt or when syscall time exhausts the remaining budget.
	start := rt.invoke(abi.SYS_STATS)
	value := u64(start)+1
	for rt.invoke(abi.SYS_STATS) < start+5 {
		for i in 0..<100_000 { value = (value * 1664525 + 1013904223) ~ (value>>16) }
	}
	if value == 0 { rt.exit(1) }
	report(" finished\r\n")
	rt.exit(0)
}
