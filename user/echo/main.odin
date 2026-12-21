package echo

import "os:protocol"
import rt "os:native"

@(export)
user_main :: proc "c" () -> ! {
	output := rt.handle(protocol.OUTPUT)
	storage: rt.Args
	for arg, i in rt.args(&storage) {
		if i != 0 {
			if _, status := rt.write_all(output, " "); status != 0 { rt.exit(1) }
		}
		if _, status := rt.write_all(output, arg); status != 0 { rt.exit(1) }
	}
	if _, status := rt.write_all(output, "\r\n"); status != 0 { rt.exit(1) }
	rt.exit(0)
}
