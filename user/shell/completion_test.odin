#+build !freestanding
package shell

import "core:testing"

@(test)
command_completion_respects_scope_and_preserves_arguments :: proc(t: ^testing.T) {
	for c in ([]struct { line: string, at: int, nested, storage: bool, result: string, caret: int }{
		{"ec", 2, false, false, "echo ", 5},
		{"cl", 2, false, false, "clear ", 6},
		{"  eco  one  two", 4, false, true, "  echo  one  two", 7},
		{"he next", 2, false, true, "help next", 5},
		{"ex", 2, false, true, "ex", 2},
		{"ex", 2, true, false, "exit ", 5},
		{"wor", 3, false, false, "wor", 3},
		{"wor", 3, true, false, "workspace ", 10},
		{"help ke", 7, false, true, "help keys ", 10},
		{"help ex", 7, false, true, "help ex", 7},
		{"shel", 4, false, true, "shel", 4},
		{"test-grid", 9, false, true, "test-grid", 9},
		{"e", 1, false, true, "e", 1},
	}) {
		line, scratch: [LINE_LIMIT]u8
		n, at := copy(line[:], transmute([]u8)c.line), c.at
		target := completion_target(line[:n], at, &scratch, c.storage, c.nested)
		m: Matches
		match_commands(&m, target, c.storage, c.nested)
		apply_completion(&m, target, &line, &n, &at)
		testing.expect_value(t, string(line[:n]), c.result)
		testing.expect_value(t, at, c.caret)
	}
}

@(test)
completion_only_lists_paths_for_path_arguments :: proc(t: ^testing.T) {
	for c in ([]struct { line: string, kind: Operand }{
		{"apps --remove gre", .Installed}, {"apps --remove-id 7", .Literal}, {"apps --prune x", .Literal},
		{"apps --restore gre", .Installed}, {"apps --restore-id 7", .Literal},
		{"echo words", .Literal}, {"write note ", .Literal}, {"bind @alias", .Literal},
		{"bind @alias ", .Directory}, {"ls ", .Directory}, {"help ", .Topic},
		{"read one ", .Literal}, {"read one\\", .Literal}, {"read 'some", .Path},
		{"copy 'some file' ", .Path}, {"move x\\ y ", .Path}, {"other ", .Literal},
		{"workspace . . . ", .Directory}, {"workspace . . . . ", .Literal},
	}) {
		scratch: [LINE_LIMIT]u8
		target := completion_target(transmute([]u8)c.line, len(c.line), &scratch, true, false)
		testing.expect_value(t, target.kind, c.kind)
	}
}

@(test)
path_completions_round_trip_through_the_parser :: proc(t: ^testing.T) {
	for c in ([]struct { line: string, at: int, name: string, directory: bool, result: string, caret: int }{
		{"read a", 6, "a b", false, "a b", 10},
		{"read 'a", 7, "a'b", false, "a'b", 11},
		{"read \"a", 7, "a\"b\\c", false, "a\"b\\c", 15},
		{"read a", 6, "a\\b'c\"d", false, "a\\b'c\"d", 16},
		{"read a\\ b", 9, "a b c", false, "a b c", 13},
		{"read ac.txt", 6, "abc.txt", false, "abc.txt", 13},
		{"read d/note", 6, "docs", true, "docs/note", 10},
		{"cd \"my", 6, "my folder", true, "my folder/", 14},
		{"read ./@n", 9, "@note", false, "./@note", 13},
	}) {
		line, scratch: [LINE_LIMIT]u8
		n, at := copy(line[:], transmute([]u8)c.line), c.at
		target := completion_target(line[:n], at, &scratch, true, false)
		m: Matches
		consider(&m, target, c.name, c.directory)
		testing.expect(t, apply_completion(&m, target, &line, &n, &at))
		testing.expect_value(t, at, c.caret)
		words: Words
		count, issue := split(line[:n], &words)
		testing.expect(t, issue == .None && count == 2)
		testing.expect_value(t, words[1], c.result)
	}
}

@(test)
ambiguous_completion_preserves_the_suffix_and_ignores_unsafe_names :: proc(t: ^testing.T) {
	line, scratch: [LINE_LIMIT]u8
	n, at := copy(line[:], transmute([]u8)string("write d/aa.txt 'two words'")), 9
	target := completion_target(line[:n], at, &scratch, true, false)
	m: Matches
	for name in ([]string{"aonea.txt", "aonlya.txt", "aBAD", "a\na.txt", "aéa.txt"}) {
		consider(&m, target, name)
	}
	testing.expect_value(t, m.count, 2)
	testing.expect(t, apply_completion(&m, target, &line, &n, &at))
	testing.expect_value(t, string(line[:n]), "write d/aona.txt 'two words'")
	testing.expect_value(t, at, 11)
	target = completion_target(line[:n], at, &scratch, true, false)
	m = {}
	for name in ([]string{"aonea.txt", "aonlya.txt", "aon1a.txt", "aon2a.txt", "aon3a.txt"}) {
		consider(&m, target, name)
	}
	testing.expect(t, m.count == 5 && m.size == 0)
	testing.expect(t, !apply_completion(&m, target, &line, &n, &at))
	testing.expect_value(t, string(line[:n]), "write d/aona.txt 'two words'")
	testing.expect_value(t, at, 11)
}

@(test)
completion_never_truncates_a_word_or_the_rest_of_a_full_line :: proc(t: ^testing.T) {
	line, scratch: [LINE_LIMIT]u8
	n, at := copy(line[:], transmute([]u8)string("read x")), 6
	name: [252]u8
	for &c in name { c = 'x' }
	original := line
	target := completion_target(line[:n], at, &scratch, true, false)
	m: Matches
	consider(&m, target, string(name[:]))
	testing.expect(t, !apply_completion(&m, target, &line, &n, &at))
	testing.expect(t, line == original && at == 6 && n == 6)
	m = {}
	consider(&m, target, string(name[:251]))
	testing.expect(t, apply_completion(&m, target, &line, &n, &at))
	testing.expect(t, n == LINE_LIMIT && at == n && line[n-1] == 'x')
	n, at = copy(line[:], transmute([]u8)string("write x ")), 7
	n += copy(line[n:], name[:])
	original = line
	target = completion_target(line[:n], at, &scratch, true, false)
	m = {}
	consider(&m, target, "x y")
	testing.expect(t, !apply_completion(&m, target, &line, &n, &at))
	testing.expect(t, line == original && n == LINE_LIMIT && at == 7)
}
