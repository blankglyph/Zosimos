#+build freestanding
package compositor

import "os:shape"
import "os:protocol"
import term "os:terminal"

SHAPING_DEMO :: #config(SHAPING_DEMO, false)
when SHAPING_DEMO {
	#assert(size_of(shape.Glyph) == 20)
	foreign {
		open_face :: proc "c" (slot: u32, bytes: rawptr, size: u32, scale: i32) -> i32 ---
		shape_range :: proc "c" (slot: u32, bytes: rawptr, size: i32, first: u32, length: i32,
		                         script, language: rawptr, language_size, rtl, liga: i32,
		                         out: ^shape.Glyph, capacity: u32) -> i32 ---
		allocation_failed :: proc "c" () -> i32 ---
	}

	harfbuzz_shape :: proc "contextless" (face: shape.Face, run: shape.Run, out: []shape.Glyph) -> (int, shape.Status) {
		n := shape_range(u32(face), raw_data(run.source), i32(len(run.source)), u32(run.first),
		                 i32(run.end-run.first), raw_data(run.script), raw_data(run.language),
		                 i32(len(run.language)), i32(run.direction == .RTL), i32(run.common_ligatures),
		                 raw_data(out), u32(len(out)))
		if allocation_failed() != 0 || n == -2 { return 0, .No_Space }
		if n <= 0 { return 0, .Failed }
		return int(n), .Ok
	}

	// These four subsets and pre-rendered masks are test inputs only.
	enable_shaping :: proc "contextless" (t: ^term.Terminal) {
		fonts := [?]string{
			#load("../../build/grid.ttf", string), #load("../../build/flow.ttf", string),
			#load("../../build/arab.ttf", string), #load("../../build/indic.ttf", string),
		}
		for font, i in fonts {
			scale := i32(20 if i == 0 else 16)*64
			require(open_face(u32(i), raw_data(font), u32(len(font)), scale) == 1 && allocation_failed() == 0)
		}
		// Verify a subrange retains paragraph-relative UTF-8 offsets. A
		// too-small glyph buffer must not trigger another fallback.
		run := shape.Run{source="xسلامx", first=1, end=9, script="Arab", language="ar", direction=.RTL}
		order := [?]shape.Face{0,2,3}
		small := shape.select_run(harfbuzz_shape, order[:], run, glyphs[:1])
		require(small.status == .No_Space)
		result := shape.select_run(harfbuzz_shape, order[:], run, glyphs[:])
		require(result.status == .Ok && result.face == 2 && result.count == 4)
		for g, i in glyphs[:result.count] { require(int(g.source_byte) == 7-2*i) }
		run = {source="中", first=0, end=3, script="Hani", language="zh"}
		require(shape.select_run(harfbuzz_shape, order[:], run, glyphs[:]).status == .Missing)
		run = {source="e\u0301", end=3, script="Latn", language="und"}
		accent := shape.select_run(harfbuzz_shape, order[:], run, glyphs[:])
		require(accent.status == .Ok && accent.count == 1 && glyphs[0].source_byte == 0)
		t.shaped_line = shape_line
	}

	// Keep the largest temporaries off the diagnostic task's stack.
	line_ink: [term.CELL_H][44*term.CELL_W]u8
	glyphs: [term.ROW_BYTES]shape.Glyph

	// This experiment only itemizes homogeneous lines. Mixed scripts,
	// unavailable glyphs and paragraphs needing reflow use the preview.
	shape_line :: proc "contextless" (t: ^term.Terminal, text: string, y, limit: int) -> int {
		if len(text) == 0 || limit > len(line_ink[0]) { return -1 }
		flow := t.source.layout == .Flow
		run := shape.Run{source=text, end=len(text), common_ligatures=flow, language="und"}
		for c in text {
			script: string
			switch {
			case c >= ' ' && c <= '~' || c == 'é' || c == '\u0301': script = "Latn"
			case c >= 0x0600 && c <= 0x06ff: script, run.direction, run.language = "Arab", .RTL, "ar"
			case c >= 0x0900 && c <= 0x097f: script, run.language = "Deva", "hi"
			case: return -1
			}
			if run.script != "" && run.script != script { return -1 }
			run.script = script
		}
		faces := [?]shape.Face{0,2,3}
		if flow { faces[0] = 1 }
		selected := shape.select_run(harfbuzz_shape, faces[:], run, glyphs[:])
		if selected.status != .Ok { return -1 }
		masks := [?]string{
			#load("../../build/grid.mask", string), #load("../../build/flow.mask", string),
			#load("../../build/arab.mask", string), #load("../../build/indic.mask", string),
		}
		mask := masks[selected.face]
		placed := glyphs[:selected.count]
		total := 0
		for g in placed {
			if int(g.id) >= len(mask)/1024 { return -1 }
			total += int(g.advance)
		}
		if total <= 0 { return -1 }
		natural := (total+32)/64
		if natural < 1 { return -1 }
		width := natural
		if !flow {
			width = 0
			it := term.Clusters{rest=text}
			for _, cells in term.next_cluster(&it) { width += cells*term.CELL_W }
		}
		if width > limit || width == 0 { return -1 }
		if y < 0 { return width }

		line_ink = {}
		pen := 0
		for g in placed {
			// Keep joining forms together. Center the whole run if there
			// is spare room, or fit all its ink inside the reserved span.
			left := pen+int(g.offset_x)
			fixed := !flow && run.script == "Latn"
			if fixed { left = left*width*64/total }
			left = (left+32)/64-8
			top := -3-int(g.offset_y)/64
			base := int(g.id)*1024
			for j in 0..<32 {
				if top+j < 0 || top+j >= len(line_ink) { continue }
				for k in 0..<32 {
					x := left+k
					if !fixed && !flow {
						if x < 0 || x >= natural { continue }
						if natural > width { x = x*width/natural } else { x += (width-natural)/2 }
					}
					if x < 0 || x >= width { continue }
					pixel := &line_ink[top+j][x]
					pixel^ = max(pixel^, mask[base+j*32+k])
				}
			}
			pen += int(g.advance)
		}
		tile: [protocol.MAX_PIXELS]protocol.RGB
		for &row, j in line_ink {
			for i := 0; i < width; i += len(tile) {
				n := min(width-i, len(tile))
				for &p, k in tile[:n] { p = t.ink[row[i+k]] }
				term.update(t, t.left+i, y+j, n, 1, tile[:n])
			}
		}
		return width
	}
}
