package protocol

import "os:abi"

// Even an empty argument needs a length byte. The shortest launch has
// a selector length, a one-byte selector and an argument count.
COUNT_MAX :: int(max(u8))
MAX_ARGUMENTS :: min(COUNT_MAX, len(abi.Payload)-3)
Arguments :: [MAX_ARGUMENTS]string

valid_selector :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 || len(name) > COUNT_MAX { return false }
	// Selectors are nonempty, NUL-free byte strings with a one-byte count.
	for c in transmute([]u8)name {
		if c == 0 { return false }
	}
	return true
}

// One counted name, one argument count, then a counted byte string per
// argument. All counts are unsigned bytes. No pointers cross address spaces.
encode_launch :: proc "contextless" (dst: []u8, name: string, args: []string) -> (int, bool) {
	if !valid_selector(name) || len(args) > MAX_ARGUMENTS { return 0, false }
	// The caller has already removed any grant labels from dst.
	budget := min(len(dst), len(abi.Payload))
	size := 2+len(name)+len(args)
	if size > budget { return 0, false }
	for arg in args {
		if len(arg) > COUNT_MAX || len(arg) > budget-size { return 0, false }
		size += len(arg)
	}
	dst[0] = u8(len(name))
	copy(dst[1:], transmute([]u8)name)
	dst[1+len(name)] = u8(len(args))
	at := 2+len(name)
	for arg in args {
		dst[at] = u8(len(arg))
		copy(dst[at+1:], transmute([]u8)arg)
		at += 1+len(arg)
	}
	return size, true
}

// Init validates the vector before creating a task. A child uses the same
// bounds checks to build local string views into its read-only startup page.
decode_args :: proc "contextless" (data: []u8, out: ^Arguments = nil) -> (int, bool) {
	if len(data) == 0 { return 0, false }
	count := int(data[0])
	if count > MAX_ARGUMENTS || count > len(data)-1 { return 0, false }
	at := 1
	for i in 0..<count {
		if at >= len(data) { return 0, false }
		size := int(data[at])
		at += 1
		if size > len(data)-at { return 0, false }
		if out != nil { out[i] = string(data[at:at+size]) }
		at += size
	}
	if at != len(data) { return 0, false }
	return count, true
}

decode_launch :: proc "contextless" (src: []u8, out: ^Arguments = nil) -> (string, []u8, bool) {
	if len(src) < 2 || len(src) > len(abi.Payload) || int(src[0]) > len(src)-2 { return "", nil, false }
	end := 1+int(src[0])
	name := string(src[1:end])
	args := src[end:]
	_, ok := decode_args(args, out)
	if !ok || !valid_selector(name) { return "", nil, false }
	return name, args, true
}
