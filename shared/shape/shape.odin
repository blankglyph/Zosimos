package shape

import "core:unicode/utf8"

// View-local types. Face IDs belong to the caller's font set. A run is a
// nonempty range of original UTF-8 with one script, language and direction.
// Itemization and the choice of safe fallback units belong to layout.
Face :: distinct u32
Direction :: enum u8 { LTR, RTL }
Run :: struct {
	source: string,
	first, end: int,
	script, language: string,
	direction: Direction,
	common_ligatures: bool,
}

Glyph :: struct {
	id, source_byte: u32,
	advance, offset_x, offset_y: i32, // 1/64 pixel, horizontal, positive y up
}

Status :: enum { Invalid, Ok, Missing, No_Space, Failed }
Shaper :: proc "contextless" (face: Face, run: Run, out: []Glyph) -> (int, Status)

Selection :: struct {
	face: Face,
	count: int,
	status: Status,
}

// Try a bounded, caller-ordered list on the complete unit. Only a coverage
// miss permits retry. A failed selection publishes no part of the scratch
// buffer. Some sequences (e.g. a requested joined emoji) need one glyph.
select_run :: proc "contextless" (shape: Shaper, faces: []Face, run: Run, out: []Glyph,
                                  require_single: bool = false) -> Selection {
	if shape == nil || len(faces) > 16 || run.first < 0 || run.end <= run.first ||
	   run.end > len(run.source) || len(run.source) > int(max(i32)) ||
	   len(run.script) != 4 || len(run.language) == 0 || len(run.language) > 63 ||
	   !utf8.valid_string(run.source) || run.source[run.first]&0xc0 == 0x80 ||
	   run.end < len(run.source) && run.source[run.end]&0xc0 == 0x80 { return {} }
	if len(out) == 0 { return {status=.No_Space} }
	for face in faces {
		n, status := shape(face, run, out)
		if status == .Missing { continue }
		if status != .Ok { return {status=status} }
		if n <= 0 || n > len(out) { return {status=.Failed} }
		missing := require_single && n != 1
		for g in out[:n] {
			at := int(g.source_byte)
			if at < run.first || at >= run.end || run.source[at]&0xc0 == 0x80 { return {status=.Failed} }
			if g.id == 0 { missing = true }
		}
		if !missing { return {face, n, .Ok} }
	}
	return {status=.Missing}
}
