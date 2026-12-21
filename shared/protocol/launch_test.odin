#+build !freestanding
package protocol

import "core:testing"
import "os:abi"

@(test)
launch_round_trip :: proc(t: ^testing.T) {
	buf: abi.Payload
	values: Arguments
	args := []string{"", "a  b", "say \"hello\"", "\x00", "雪", ""}
	size, ok := encode_launch(buf[:], "my app", args)
	testing.expect(t, ok)
	name, data, decoded := decode_launch(buf[:size])
	testing.expect(t, decoded && name == "my app")
	n, valid := decode_args(data, &values)
	testing.expect(t, valid && n == len(args))
	for arg, i in args { testing.expect_value(t, values[i], arg) }

	for i in 0..<size {
		_, _, accepted := decode_launch(buf[:i])
		testing.expect(t, !accepted)
	}
	_, _, trailing := decode_launch(buf[:size+1])
	testing.expect(t, !trailing)
}

@(test)
launch_limits :: proc(t: ^testing.T) {
	buf: abi.Payload
	chars: [256]u8
	for &c in chars { c = 'x' }
	full := []string{string(chars[:255]), string(chars[:252])}
	n, ok := encode_launch(buf[:], "x", full)
	testing.expect(t, ok && n == len(buf))
	_, _, valid := decode_launch(buf[:])
	testing.expect(t, valid)
	_, short := encode_launch(buf[:len(buf)-1], "x", full)
	testing.expect(t, !short)
	_, long_arg := encode_launch(buf[:], "x", []string{string(chars[:])})
	testing.expect(t, !long_arg)
	_, empty := encode_launch(buf[:], "", nil)
	_, padded := encode_launch(buf[:], "init\x00", nil)
	_, long_name := encode_launch(buf[:], string(chars[:]), nil)
	testing.expect(t, !empty && !padded && !long_name)

	size_max, fits := encode_launch(buf[:], string(chars[:255]), []string{string(chars[:254])})
	selector, _, decoded := decode_launch(buf[:size_max])
	testing.expect(t, fits && size_max == len(buf) && decoded && selector == string(chars[:255]))

	// A larger scratch buffer cannot extend the wire format. This vector
	// is otherwise well formed, including both 255-byte fields.
	large: [len(abi.Payload)+1]u8
	copy(large[:], buf[:])
	large[1+255+1] = 255
	_, _, accepted := decode_launch(large[:])
	over := []string{string(chars[:255])}
	_, too_big := encode_launch(buf[:], string(chars[:255]), over)
	_, encoded := encode_launch(large[:], string(chars[:255]), over)
	testing.expect(t, !accepted && !too_big && !encoded)
}

@(test)
launch_argument_count :: proc(t: ^testing.T) {
	// Even 256 empty strings fit the byte budget. The count cannot encode them.
	many: [256]string
	buf: abi.Payload
	_, overflow := encode_launch(buf[:], "x", many[:])
	testing.expect(t, !overflow)
	many[0], many[127], many[254] = "\x00", " ", "last"
	size, ok := encode_launch(buf[:], "x", many[:255])
	testing.expect(t, ok && buf[2] == 255)
	if !ok { return }
	values: Arguments
	name, data, decoded := decode_launch(buf[:size], &values)
	testing.expect(t, decoded && name == "x" && data[0] == 255)
	for arg, i in many[:255] { testing.expect_value(t, values[i], arg) }

	_, _, truncated := decode_launch(buf[:size-1])
	_, _, trailing := decode_launch(buf[:size+1])
	testing.expect(t, !truncated && !trailing)
	// A forged smaller count must not hide the last argument.
	buf[2] = 254
	_, _, short_count := decode_launch(buf[:size])
	testing.expect(t, !short_count)
}
