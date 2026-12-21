package sha256

// SHA-256 for build identity. The host library depends on OS CPU discovery
// unavailable on the freestanding target. Keep the portable implementation
// checked against the host library across block and padding boundaries.
SHA256 :: struct {
	state: [8]u32,
	buffer: [64]u8,
	bytes: u64,
}

start_hash :: proc "contextless" () -> SHA256 {
	return {state={0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
	               0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19}}
}

@(private)
rotate :: proc "contextless" (x: u32, n: uint) -> u32 {
	return x >> n | x << (32-n)
}

@(private)
compress :: proc "contextless" (s: ^SHA256, block: []u8) {
	K := [64]u32{
		0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
		0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
		0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
		0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
		0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
		0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
		0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
		0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
	}
	w: [64]u32
	for i in 0..<16 {
		b := block[i*4:]
		w[i] = u32(b[0])<<24 | u32(b[1])<<16 | u32(b[2])<<8 | u32(b[3])
	}
	for i in 16..<64 {
		x, y := w[i-15], w[i-2]
		a := rotate(x, 7) ~ rotate(x, 18) ~ (x >> 3)
		b := rotate(y, 17) ~ rotate(y, 19) ~ (y >> 10)
		w[i] = w[i-16]+a+w[i-7]+b
	}
	a, b, c, d := s.state[0], s.state[1], s.state[2], s.state[3]
	e, f, g, h := s.state[4], s.state[5], s.state[6], s.state[7]
	for value, i in w {
		s1 := rotate(e, 6) ~ rotate(e, 11) ~ rotate(e, 25)
		t1 := h+s1+((e & f) ~ (g &~ e))+K[i]+value
		s0 := rotate(a, 2) ~ rotate(a, 13) ~ rotate(a, 22)
		t2 := s0+((a & b) ~ (a & c) ~ (b & c))
		h, g, f, e, d, c, b, a = g, f, e, d+t1, c, b, a, t1+t2
	}
	for value, i in ([8]u32{a,b,c,d,e,f,g,h}) { s.state[i] += value }
}

hash_bytes :: proc "contextless" (s: ^SHA256, data: []u8) {
	n := int(s.bytes%64)
	s.bytes += u64(len(data))
	rest := data
	if n != 0 {
		used := copy(s.buffer[n:], rest)
		if n+used < 64 { return }
		compress(s, s.buffer[:])
		rest = rest[used:]
	}
	for len(rest) >= 64 {
		compress(s, rest[:64])
		rest = rest[64:]
	}
	copy(s.buffer[:], rest)
}

finish_hash :: proc "contextless" (s: ^SHA256) -> (result: [32]u8) {
	padding: [72]u8
	padding[0] = 0x80
	length := 64-int(s.bytes%64)
	if length < 9 { length += 64 }
	for i in 0..<8 { padding[length-1-i] = u8((s.bytes*8) >> uint(8*i)) }
	hash_bytes(s, padding[:length])
	for &b, i in result { b = u8(s.state[i/4] >> uint(24-8*(i%4))) }
	return
}

hex :: proc "contextless" (digest: [32]u8) -> (out: [64]u8) {
	alphabet := "0123456789abcdef"
	for byte, i in digest {
		out[i*2], out[i*2+1] = alphabet[byte>>4], alphabet[byte&15]
	}
	return
}
