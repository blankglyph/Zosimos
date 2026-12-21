#+build !freestanding
package shell

import "core:testing"

@(test)
path_keeps_the_origin_separate_from_the_leaf :: proc(t: ^testing.T) {
	p: Path
	for c in ([]struct { arg, binding, parent, leaf: string, up: u64 }{
		{"@home/work/note", "@home", "work", "note", 0},
		{"@repo/dir/../note", "@repo", "", "note", 0},
		{"./@home/note", "", "@home", "note", 0},
		{"../sibling/./note", "", "sibling", "note", 1},
		{"a/../../../note", "", "", "note", 2},
		{"@home", "@home", "", "", 0},
		{".", "", "", "", 0},
		{"..", "", "", "", 1},
	}) {
		testing.expect_value(t, normalize(&p, c.arg), "")
		testing.expect(t, p.binding == c.binding && p.up == c.up)
		testing.expect_value(t, pop(&p), c.leaf)
		testing.expect_value(t, string(p.bytes[:p.n]), c.parent)
	}
	for arg in ([]string{"@home/..", "@project/a/../..", "@", "//", "x//y"}) {
		testing.expect(t, normalize(&p, arg) != "")
	}
}

@(test)
save_as_suggests_a_complete_sibling_or_nothing :: proc(t: ^testing.T) {
	buf: [LINE_LIMIT]u8
	for c in ([]struct { path, suggested: string }{
		{"@project/dir.with.dot/note.md", "@project/dir.with.dot/note-copy.md"},
		{"../a b", "../a b-copy"}, {"./@name", "./@name-copy"},
		{".profile", ".profile-copy"}, {"bad/", ""}, {"bad/..", ""},
	}) {
		n := suggest_copy(buf[:], c.path)
		testing.expect_value(t, string(buf[:n]), c.suggested)
	}
	testing.expect_value(t, suggest_copy(buf[:10], "ab.txt"), 0)
}
