package terminal_io

import "core:unicode/utf8"

// Temporary metrics for the existing bitmap preview. Strip empty side
// bearings and add two pixels of spacing. Unsupported clusters use hex.
Mask_Metric :: struct { start, width, advance: int }
Mask_Metrics :: [95]Mask_Metric

preview_metrics :: proc "contextless" (metrics: ^Mask_Metrics) {
	metrics[0] = {0, 0, 7}
	font := FONT
	for i in 1..<len(metrics) {
		left, end := CELL_W, 0
		base := i*CELL_W*CELL_H
		for j in 0..<CELL_W*CELL_H {
			if font[base+j] != 0 {
				left = min(left, j%CELL_W)
				end = max(end, j%CELL_W+1)
			}
		}
		width := max(0, end-left)
		metrics[i] = {left, width, width+2}
	}
}

preview_metric :: proc "contextless" (metrics: ^Mask_Metrics, part: string) -> Mask_Metric {
	if len(part) == 1 && part[0] >= ' ' && part[0] <= '~' { return metrics[part[0]-' '] }
	return {0, 0, CELL_W}
}

// Each visual line borrows its original byte range from the snapshot.
// Keep only the last viewport of lines, even for a long unbroken word.
Flow_Line :: struct { text: string, advance: int, shaped: bool }
Flow_Lines :: struct {
	lines: [len(Terminal{}.lines)]Flow_Line,
	count: int,
}

keep_line :: proc "contextless" (out: ^Flow_Lines, text: string, advance: int, shaped := false) {
	out.lines[out.count%len(out.lines)] = {text, advance, shaped}
	out.count += 1
}

// Prefer a break after a space. If a single word is wider than the view,
// break at a grapheme boundary. Retain spaces and explicit empty paragraphs.
wrap_paragraph :: proc "contextless" (out: ^Flow_Lines, text: string, limit: int, metrics: ^Mask_Metrics) {
	start, at, width := 0, 0, 0
	last_space, space_width := 0, 0
	it := Clusters{rest=text}
	for part, _ in next_cluster(&it) {
		advance := preview_metric(metrics, part).advance
		if width+advance > limit && last_space > start {
			keep_line(out, text[start:last_space], space_width)
			start, width = last_space, width-space_width
		}
		if width+advance > limit && at > start {
			keep_line(out, text[start:at], width)
			start, width = at, 0
		}
		width += advance
		at += len(part)
		if part == " " { last_space, space_width = at, width }
	}
	keep_line(out, text[start:], width)
}

draw_flow :: proc "contextless" (t: ^Terminal) {
	metrics: Mask_Metrics
	preview_metrics(&metrics)
	limit := t.columns*CELL_W
	if t.narrow { limit /= 2 }
	out: Flow_Lines
	for &paragraph in t.source.lines[:t.source.row+1] {
		if t.shaped_line != nil {
			text := row_text(&paragraph)
			if advance := t.shaped_line(t, text, -1, limit); advance >= 0 {
				keep_line(&out, text, advance, true)
				continue
			}
		}
		wrap_paragraph(&out, row_text(&paragraph), limit, &metrics)
	}
	first := max(0, out.count-t.rows)
	for i in first..<out.count {
		line := out.lines[i%len(out.lines)]
		it := Clusters{rest=line.text}
		x, y := t.left, t.top+(i-first)*CELL_H
		if line.shaped && t.shaped_line(t, line.text, y, limit) >= 0 { it = {} }
		for part, _ in next_cluster(&it) {
			if t.submit == nil { return }
			metric := preview_metric(&metrics, part)
			if metric.width > 0 {
				draw_mask(t, x, y, part[0], metric.start, metric.width)
			} else if part != " " {
				c, _ := utf8.decode_rune(part)
				missing_glyph(t, x, y, c)
			}
			x += metric.advance
		}
		if i == out.count-1 && t.mode == .Focused {
			fill(t, t.left+min(line.advance, limit-2), y+3, 2, CELL_H-6, t.accent)
		}
	}
}
