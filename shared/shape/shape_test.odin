#+build !freestanding
package shape

import "core:testing"

// This backend has no HarfBuzz types. Simulate an incomplete face, a face
// with separate components and one with a joined glyph.
trial :: proc "contextless" (face: Face, run: Run, out: []Glyph) -> (int, Status) {
	if len(out) < 2 { return 0, .No_Space }
	out[0] = {1, u32(run.first), 64, 0, 0}
	out[1] = {2, u32(run.end-4), 64, 0, 0}
	switch face {
	case 1: out[1].id = 0
	case 2:
	case 3: return 1, .Ok
	case 4: out[0].source_byte += 1
	case 5: return 3, .Ok
	case: return 0, .Failed
	}
	return 2, .Ok
}

sample :: Run{source="x👩\u200d💻y", first=1, end=12, script="Zyyy", language="und"}

@(test)
whole_unit_fallback :: proc(t: ^testing.T) {
	out: [2]Glyph
	faces := [?]Face{1,2,3}
	choice := select_run(trial, faces[:], sample, out[:])
	testing.expect(t, choice == Selection{2, 2, .Ok} && out[1].source_byte == 8)
	choice = select_run(trial, faces[:], sample, out[:], require_single=true)
	testing.expect(t, choice == Selection{3, 1, .Ok} && out[0].source_byte == 1)
	choice = select_run(trial, faces[:2], sample, out[:], require_single=true)
	testing.expect(t, choice.status == .Missing && choice.count == 0)
}

@(test)
engine_failure_is_not_missing_coverage :: proc(t: ^testing.T) {
	out: [2]Glyph
	for face in ([?]Face{4,5,6}) {
		choice := select_run(trial, []Face{face,3}, sample, out[:])
		testing.expect(t, choice.status == .Failed && choice.count == 0)
	}
	choice := select_run(trial, []Face{1,3}, sample, out[:1])
	testing.expect(t, choice.status == .No_Space && choice.count == 0)
}

@(test)
reject_broken_source_ranges :: proc(t: ^testing.T) {
	out: [2]Glyph
	for i in 0..<5 {
		run := sample
		switch i {
		case 0: run.first = -1
		case 1: run.first = 2
		case 2: run.end = 11
		case 3: run.end = 14
		case 4: run.end = run.first
		}
		choice := select_run(trial, []Face{3}, run, out[:])
		testing.expect(t, choice.status == .Invalid && choice.count == 0)
	}
}
