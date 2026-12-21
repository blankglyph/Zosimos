#+build !freestanding
package protocol

import "core:testing"
import "os:abi"

@(test)
named_startup_grants :: proc(t: ^testing.T) {
	start: abi.Startup
	testing.expect_value(t, add_grant(&start, "document"), 2)
	testing.expect_value(t, add_grant(&start, OUTPUT), 3)
	testing.expect_value(t, find_grant(&start, OUTPUT), 3)
	testing.expect_value(t, find_grant(&start, "document"), 2)
	testing.expect_value(t, find_grant(&start, "Document"), abi.NOT_FOUND)
	testing.expect_value(t, add_grant(&start, "document"), abi.INVALID)
	testing.expect_value(t, add_grant(&start, ""), abi.INVALID)
	testing.expect_value(t, add_grant(&start, "a\x00b"), abi.INVALID)
	testing.expect_value(t, add_grant(&start, "01234567890123456789012345678901"), abi.INVALID)
	for &grant in start.grants[4:] { grant.length = 1 }
	testing.expect_value(t, add_grant(&start, "another"), abi.NO_SPACE)
	start.grants[2].length = 255
	testing.expect_value(t, find_grant(&start, "document"), abi.INVALID)
}

@(test)
launch_offers_round_trip :: proc(t: ^testing.T) {
	m: abi.Message
	grants := []Grant{{"doc", 0x1234_000f}, {"log", 2}}
	offers, ok := encode_request(&m, grants, "test", []string{"", "a b"})
	testing.expect(t, ok && offers[0] == 0x1234_000f && offers[1] == 2)
	names: Grant_Names
	name, launch, valid := decode_request(&m, names[:2])
	testing.expect(t, valid && name == "test" && names[0] == "doc" && names[1] == "log")
	values: Arguments
	selector, args, decoded := decode_launch(launch, &values)
	testing.expect(t, decoded && selector == name)
	count := int(args[0])
	testing.expect(t, decoded && count == 2 && values[0] == "" && values[1] == "a b")
	size := m.length
	for i in 0..<size {
		m.length = i
		_, _, accepted := decode_request(&m, names[:2])
		testing.expect(t, !accepted)
	}
	m.length = size
	// A caller can bypass the encoder. Check duplicate and reserved labels in init too.
	copy(m.bytes[5:8], m.bytes[1:4])
	_, _, duplicate := decode_request(&m, names[:2])
	testing.expect(t, !duplicate)
	copy(m.bytes[5:8], []u8{'o','s','.'})
	_, _, reserved := decode_request(&m, names[:2])
	testing.expect(t, !reserved)
	for bad in ([]Grant{{"doc", 2}, {INPUT, 2}, {"", 2}, {"x", 0}, {"x", 256}}) {
		grants[1] = bad
		_, accepted := encode_request(&m, grants, "test", nil)
		testing.expect(t, !accepted)
	}
	many := [9]Grant{
		{"a", 2}, {"b", 3}, {"c", 4}, {"d", 5}, {"e", 6},
		{"f", 7}, {"g", 8}, {"h", 9}, {"i", 10},
	}
	full, fits := encode_request(&m, many[:8], "x", nil)
	testing.expect(t, fits)
	for g, i in many[:8] { testing.expect_value(t, full[i], u64(g.handle)) }
	_, excess := encode_request(&m, many[:], "x", nil)
	testing.expect(t, !excess)
	// The labels and arguments share the same message budget.
	buf: [255]u8
	_, overflow := encode_request(&m, many[:8], "x", []string{string(buf[:]), string(buf[:240])})
	testing.expect(t, !overflow)
}

@(test)
launch_budget_with_grants :: proc(t: ^testing.T) {
	// Two 4-byte labels + 7 bytes for "probe" and both counts +
	// 255 length bytes leave exactly 242 bytes of argument content.
	grants := []Grant{{"doc", 2}, {"log", 3}}
	args: [255]string
	bytes: [243]u8
	for &c, i in bytes { c = u8(i) }
	args[254] = string(bytes[:242])
	m: abi.Message
	_, fits := encode_request(&m, grants, "probe", args[:])
	testing.expect(t, fits && m.length == len(m.bytes))
	if !fits { return }
	names: Grant_Names
	name, launch, valid := decode_request(&m, names[:2])
	testing.expect(t, valid && name == "probe" && names[0] == "doc" && names[1] == "log")
	values: Arguments
	_, data, decoded := decode_launch(launch, &values)
	testing.expect(t, decoded && data[0] == 255 && values[254] == args[254])
	m.length -= 1
	_, _, truncated := decode_request(&m, names[:2])
	m.length += 2
	_, _, oversized := decode_request(&m, names[:2])
	testing.expect(t, !truncated && !oversized)

	args[254] = string(bytes[:])
	_, overflow := encode_request(&m, grants, "probe", args[:])
	_, unlabelled := encode_request(&m, nil, "probe", args[:])
	testing.expect(t, !overflow && unlabelled)
}

@(test)
output_offer :: proc(t: ^testing.T) {
	m: abi.Message
	names: Grant_Names
	grants := [9]Grant{
		{"a", 2}, {"b", 3}, {"c", 4}, {"d", 5}, {"e", 6},
		{"f", 7}, {"g", 8}, {OUTPUT, 9}, {"h", 10},
	}
	offers, fits := encode_request(&m, grants[:8], "echo", nil)
	name, _, valid := decode_request(&m, names[:])
	testing.expect(t, fits && valid && name == "echo" && names[7] == OUTPUT && offers[7] == 9)
	_, over := encode_request(&m, grants[:], "echo", nil)
	_, duplicate := encode_request(&m, []Grant{{OUTPUT, 2}, {OUTPUT, 3}}, "echo", nil)
	_, missing := encode_request(&m, []Grant{{OUTPUT, 0}}, "echo", nil)
	testing.expect(t, !over && !duplicate && !missing)

	// The zero tag consumes one offered endpoint and one byte of the payload.
	chars: [255]u8
	args := []string{string(chars[:]), string(chars[:251])}
	_, exact := encode_request(&m, grants[7:8], "x", args)
	testing.expect(t, exact && m.length == len(m.bytes) && m.bytes[0] == 0)
	_, _, no_offer := decode_request(&m, nil)
	args[1] = string(chars[:252])
	_, overflow := encode_request(&m, grants[7:8], "x", args)
	testing.expect(t, !no_offer && !overflow)

	// Bypass the encoder. Neither a duplicate tag nor reserved text is valid.
	m.length = u64(copy(m.bytes[:], transmute([]u8)string("\x00\x00\x01x\x00")))
	_, _, twice := decode_request(&m, names[:2])
	m.length = u64(copy(m.bytes[:], transmute([]u8)string("\x09os.output\x01x\x00")))
	_, _, forged := decode_request(&m, names[:1])
	testing.expect(t, !twice && !forged)
}

@(test)
complete_input_routes :: proc(t: ^testing.T) {
	for i in 0..<2 {
		own, other := input_route(i), input_route(1-i)
		testing.expect(t, valid_input_route(own))
		testing.expect(t, !valid_input_route({own.read, other.status, own.target}))
		testing.expect(t, !valid_input_route({own.read, own.status, other.target}))
		testing.expect(t, !valid_input_route({own.read | 1<<63, own.status, own.target}))
	}
}

@(test)
only_the_named_exit_can_be_acknowledged :: proc(t: ^testing.T) {
	record := Exit_Report{instance=4, result={kind=.Exited, exit_code=9}}
	m := abi.Message{}
	for _ in 0..<2 {
		m = {}
		testing.expect_value(t, exit_request(&record, &m), 0)
		testing.expect(t, m.length == size_of(record) && record.instance == 4)
	}
	m = {length=8}
	m.bytes[0] = 3
	testing.expect_value(t, exit_request(&record, &m), abi.DENIED)
	m.length, m.bytes[0] = 8, 4
	testing.expect_value(t, exit_request(&record, &m), 0)
	testing.expect_value(t, exit_request(&record, &m), abi.WOULD_BLOCK)
}

@(test)
document_offer :: proc(t: ^testing.T) {
	m: abi.Message
	names: Grant_Names
	_, ok := encode_request(&m, []Grant{{OUTPUT, 2}, {READ_DOCUMENT, 3}}, "reader", nil)
	name, _, valid := decode_request(&m, names[:2])
	testing.expect(t, ok && valid && name == "reader" && m.bytes[1] == READ_TAG && names[1] == READ_DOCUMENT)
	m.bytes[0] = READ_TAG
	_, _, duplicate := decode_request(&m, names[:2])
	m.length = u64(copy(m.bytes[:], transmute([]u8)string("\x13os.document.read.v1\x01a\x00")))
	_, _, forged := decode_request(&m, names[:1])
	testing.expect(t, !duplicate && !forged)
}
