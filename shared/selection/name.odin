// Reusable filename controls. Labels are never input to a provider.
package selection

import "os:protocol"
import fs "os:storage"

Name :: struct #packed {
	count: u8,
	bytes: [255]u8,
}

value :: proc "contextless" (n: ^Name) -> string {
	return string(n.bytes[:n.count])
}

assign :: proc "contextless" (n: ^Name, text: string) -> bool {
	if !fs.valid_name(text) || len(text) > len(n.bytes) { return false }
	n^ = {}
	n.count = u8(copy(n.bytes[:],transmute([]u8)text))
	return true
}

Field :: struct {
	name: Name,
	at: int,
	error: enum { None, Overflow, Invalid },
}

boundary :: proc "contextless" (n: ^Name, at: int) -> bool {
	return at == int(n.count) || n.bytes[at] & 0xc0 != 0x80
}

step :: proc "contextless" (f: ^Field, delta: int) -> int {
	i := f.at
	for 0 <= i+delta && i+delta <= int(f.name.count) {
		i += delta
		if boundary(&f.name,i) { break }
	}
	return i
}

edit :: proc "contextless" (f: ^Field,k: u8) {
	n := &f.name
	count := int(n.count)
	switch k {
	case 1: f.at = 0; return
	case 5: f.at = count; return
	case 2: f.at = step(f,-1); return
	case 6: f.at = step(f,1); return
	case 8,127,4:
		i,j := f.at,f.at
		if k == 4 { j = step(f,1) } else { i = step(f,-1) }
		if i == j { return }
		copy(n.bytes[i:],n.bytes[j:count])
		n.count -= u8(j-i)
		for &b in n.bytes[n.count:count] { b = 0 }
		f.at = i
	case:
		if k < 32 || k >= 127 { return }
		if count == len(n.bytes) { f.error = .Overflow; return }
		for j := count; j > f.at; j -= 1 { n.bytes[j] = n.bytes[j-1] }
		n.bytes[f.at] = k
		n.count += 1
		f.at += 1
	}
	f.error = .None
}

submit :: proc "contextless" (f: ^Field) -> bool {
	if f.error == .Overflow { return false }
	if !fs.valid_name(value(&f.name)) { f.error = .Invalid; return false }
	return true
}

Label :: [4*255+1]u8

// Escape spaces as well as non-ASCII bytes and the literal escape marker.
// A byte sequence has exactly one representation, including trailing spaces.
label :: proc "contextless" (dst: ^Label, name: ^Name, caret := -1) -> (string,int) {
	hex := "0123456789ABCDEF"
	j,pos := 0,0
	for i in 0..=int(name.count) {
		if i == caret { pos = j; dst[j] = '_'; j += 1 }
		if i == int(name.count) { break }
		b := name.bytes[i]
		if b >= 33 && b <= 126 && b != '\\' { dst[j] = b; j += 1 }
		else {
			dst[j],dst[j+1],dst[j+2],dst[j+3] = '\\','x',hex[b>>4],hex[b&15]
			j += 4
		}
	}
	return string(dst[:j]),pos
}

// A short label is a hint only. Review pages always use the complete label.
compact :: proc "contextless" (dst: []u8, name: ^Name) -> string {
	buf: Label
	s,_ := label(&buf,name)
	if len(dst) < 5 { return "" }
	if len(s) <= len(dst) { return string(dst[:copy(dst,transmute([]u8)s)]) }
	a := (len(dst)-3)/2
	copy(dst[:a],buf[:a])
	copy(dst[a:],transmute([]u8)string("..."))
	copy(dst[a+3:],buf[len(s)-(len(dst)-a-3):len(s)])
	return string(dst)
}

review_key :: proc "contextless" (at: ^int, width, length: int, k: u8) {
	last := max(0,(length-1)/width)*width
	switch k {
	case 2,protocol.KEY_UP,protocol.KEY_PAGE_UP: at^ = max(0,at^-width)
	case 6,protocol.KEY_DOWN,protocol.KEY_PAGE_DOWN: at^ = min(last,at^+width)
	case 1: at^ = 0
	case 5: at^ = last
	}
}
