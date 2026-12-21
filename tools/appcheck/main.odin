package appcheck

import "core:fmt"
import "core:os"
import "os:application"

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("Usage: appcheck FILE")
		os.exit(2)
	}
	bytes, err := os.read_entire_file(os.args[1], context.allocator)
	if err != nil {
		fmt.eprintln("Cannot read package.", err)
		os.exit(1)
	}
	defer delete(bytes)
	h, _, issue := application.parse(bytes)
	if issue != "" {
		fmt.eprintln(issue)
		os.exit(1)
	}
	fmt.printf("ABI %d, %d executable bytes, os.output only\n", h.native_abi, h.executable_size)
}
