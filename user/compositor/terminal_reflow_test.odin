#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"
import "os:render"
import term "os:terminal"

retained_row :: term.retained_row
prepare_grid :: term.prepare_grid

@(private)
sample_write :: proc(t: ^testing.T, doc: ^term.Text_Buffer, text: string) {
	m := abi.Message{op=protocol.WRITE,length=u64(len(text))}
	copy(m.bytes[:],transmute([]u8)text)
	input: term.Queue
	rc, _ := term.session_request(doc,&input,&m)
	testing.expect(t,rc == len(text))
}

@(private)
sample_edit :: proc(t: ^testing.T, doc: ^term.Text_Buffer, draft: string, cursor: int) {
	m: abi.Message
	testing.expect(t,protocol.encode_line(&m,transmute([]u8)draft,cursor))
	input: term.Queue
	rc, _ := term.session_request(doc,&input,&m)
	testing.expect(t,rc == 0)
}

// Exercise the actual frozen transfer and view decoder on every layout.
@(private)
read_grid :: proc(t: ^testing.T, doc, view: ^term.Text_Buffer) {
	view^ = {columns=doc.columns,rows=doc.rows}
	frozen, pending: term.Screen_Transfer
	for _ in 0..<doc.rows {
		m: abi.Message
		term.screen_request(&m,protocol.SCREEN_READ,&pending)
		ok, _ := term.screen_reply(&frozen,doc,&m)
		valid, done := term.accept_screen(&pending,view,&m)
		if !testing.expect(t,ok && valid) { return }
		if done {
			testing.expect(t,view.revision == doc.revision && view.history == {} && view.edit_length == 0)
			return
		}
		testing.expect(t,view.revision == 0)
	}
	testing.expect(t,false)
}

@(private)
SHELL_PREFIX :: "zosimos> "

// Independent ASCII oracle. Start from the original hard lines and
// slice by cell count, including empty paragraphs and exact margins.
@(private)
check_reflow_rows :: proc(t: ^testing.T, doc: ^term.Text_Buffer, lines: []string, cursor: int, pinned: bool, unused := 0) {
	width := doc.columns
	want: [64]string
	soft: [64]bool
	n, tail := 0,0
	for text in lines {
		tail = n
		for start := 0; ; start += width {
			want[n], soft[n] = text[start:min(start+width,len(text))],start > 0
			n += 1
			if start+width >= len(text) { break }
		}
	}
	history := max(0,n-doc.rows+unused)
	if !testing.expect(t,doc.history.count == history && doc.row == n-history-1) { return }
	for i in 0..<n {
		row, joined := retained_row(doc,i-history)
		testing.expectf(t,term.row_text(row) == want[i] && joined == soft[i],"retained row %d at %d columns",i,width)
	}
	draft := lines[len(lines)-1][len(SHELL_PREFIX):]
	testing.expect(t,doc.edit_length == len(draft) && doc.cursor_back == len(draft)-cursor)
	view: term.Text_Buffer
	read_grid(t,doc,&view)
	room := doc.rows-(n-tail)-1
	back := history if pinned else 0
	count := history if room > 0 else 0
	testing.expect(t,doc.history.back == back && int(view.track.back) == back && int(view.track.count) == count)
	first_tail := tail-history
	if pinned { first_tail = room+1 }
	testing.expect(t,view.row == first_tail+n-tail-1)
	for i in 0..=view.row {
		j := history+i
		if pinned {
			if i == room {
				marker := "-- earlier output / live below --"
				testing.expect(t,term.row_text(&view.lines[i]) == marker[:min(width,len(marker))] && !view.lines[i].continued)
				continue
			}
			j = i if i < room else tail+i-first_tail
		}
		testing.expectf(t,term.row_text(&view.lines[i]) == want[j] && view.lines[i].continued == (i > 0 && soft[j]),
		                "visible row %d at %d columns",i,width)
	}
	pos := len(SHELL_PREFIX)+cursor
	offset := min(pos/width,n-tail-1)
	x,y,ok := term.line_position(view.lines[:],view.column,view.row,view.cursor_back)
	testing.expectf(t,ok && x == pos-offset*width && y == first_tail+offset,"caret (%d,%d) at %d columns",x,y,width)
	testing.expect(t,view.column == len(want[n-1]))
}

@(private)
test_grid_doc :: proc() -> term.Text_Buffer {
	w,h := term.dimensions({protocol.WINDOW_WIDTH,protocol.WINDOW_HEIGHT})
	return {revision=1,columns=w,rows=h,history={enabled=true}}
}

// Host model only. Each call is one serialized session turn. A proposed
// revision can also be the revision of an unrelated edit. Retain the
// source, including edit authority, which can change without a revision.
@(private)
Grid_Plan :: struct {
	owner: ^term.Text_Buffer,
	offer: Geometry_Change,
	source, prepared: term.Text_Buffer,
	ticket: render.Output_Ticket,
}

@(private)
prepare_resize :: proc(plan: ^Grid_Plan, g: ^Window_Geometry, doc: ^term.Text_Buffer) -> bool {
	if plan.ticket != {} || g.pending != {} || !g.active.resize || g.revoked { return false }
	plan.owner = nil
	r := g.active.area
	w,h := term.dimensions({r.width,r.height})
	if !prepare_grid(doc,&plan.prepared,w,h) { return false }
	plan.owner, plan.offer, plan.source = doc, g.active, doc^
	return true
}

// Drop a stale image before submission. Prepare and render again on
// the same live offer, or reject it if the newest edit no longer fits.
@(private)
stage_resize :: proc(plan: ^Grid_Plan, g: ^Window_Geometry, doc: ^term.Text_Buffer,
                     ticket: render.Output_Ticket) -> bool {
	if plan.owner != doc || plan.ticket != {} || plan.source != doc^ { return false }
	r := plan.offer.area
	if !stage_geometry(g,plan.offer,{r.width,r.height},ticket) { return false }
	plan.ticket = ticket
	return true
}

@(private)
Grid_Result :: enum { Ignored, Refused, Applied, Redraw, Restore }

@(private)
finish_resize :: proc(plan: ^Grid_Plan, g: ^Window_Geometry, doc: ^term.Text_Buffer,
                      ticket: render.Output_Ticket, presented: bool) -> Grid_Result {
	if plan.owner != doc || plan.offer != g.active || plan.ticket != ticket ||
	   !finish_geometry(g,ticket,presented) { return .Ignored }
	plan.owner, plan.ticket = nil, {}
	if !presented { return .Refused }
	if doc^ == plan.source {
		doc^ = plan.prepared
		return .Applied
	}

	// The old image really landed. Reuse the retired source as scratch.
	// Failure keeps the live document intact and requires an explicit
	// correction to its old grid. Never report newer text as displayed.
	if !prepare_grid(doc,&plan.source,plan.prepared.columns,plan.prepared.rows) { return .Restore }
	doc^ = plan.source
	return .Redraw
}

@(private)
test_resize :: proc(t: ^testing.T, g: ^Window_Geometry, doc: ^term.Text_Buffer, target: protocol.Rect, accept := true) {
	before := doc^
	area := g.confirmed
	testing.expect(t,preview_geometry(g,target,true))
	offer, sent := next_geometry(g,{g.last_offer+1,true,true})
	w,h := term.dimensions({target.width,target.height})
	plan: Grid_Plan
	if !testing.expect(t,sent && offer.resize && prepare_resize(&plan,g,doc)) { return }
	ticket := render.Output_Ticket{g.generation,g.last_output+1,{1,2,offer.serial}}
	testing.expect(t,stage_resize(&plan,g,doc,ticket))
	stale := ticket
	stale.frame.sequence += 1
	testing.expect(t,finish_resize(&plan,g,doc,stale,true) == .Ignored && g.confirmed == area && doc^ == before)
	result := finish_resize(&plan,g,doc,ticket,accept)
	if accept {
		testing.expect(t,result == .Applied && g.confirmed == target && doc.columns == w && doc.rows == h && doc.revision == before.revision+1)
	} else {
		testing.expect(t,result == .Refused && g.confirmed == area && doc^ == before)
	}
}

@(test)
terminal_resize_preserves_wrapped_history_and_both_drafts :: proc(t: ^testing.T) {
	a,b := test_grid_doc(),test_grid_doc()
	sample_write(t,&b,"other session\n> ")
	sample_edit(t,&b,"do not replace this other draft",6)
	peer := b
	draft :: "this is a wrapped draft with two  spaces and a caret inside the first line  "
	lines := []string{
		"first retained output", "", "01234567890123456789012345678901234567890123",
		"explicit after a full row", "a long line that has a soft wrap and keeps both its trailing spaces  ",
		"four", "five", "six", "seven", "eight", SHELL_PREFIX+draft,
	}
	for line in lines[:len(lines)-1] {
		sample_write(t,&a,line)
		sample_write(t,&a,"\n")
	}
	sample_write(t,&a,SHELL_PREFIX)
	sample_edit(t,&a,draft,23)
	original := protocol.Rect{10,10,660,344}
	narrow := protocol.Rect{10,10,496,372}
	wide := protocol.Rect{10,10,795,316}
	g,ok := start_geometry(10,7,{1280,800},original)
	testing.expect(t,ok && a.columns == 44 && a.rows == 8)
	check_reflow_rows(t,&a,lines,23,false)
	testing.expect(t,term.scroll_rows(&a,100))
	check_reflow_rows(t,&a,lines,23,true)
	for target in ([]protocol.Rect{narrow,wide,original}) {
		test_resize(t,&g,&a,target)
		check_reflow_rows(t,&a,lines,23,true)
		testing.expect(t,term.scroll_rows(&a,-100))
		check_reflow_rows(t,&a,lines,23,false)
		if target == wide {
			// This anchor falls inside a wrapped output paragraph.
			testing.expect(t,term.scroll_rows(&a,1))
			frozen := a
			attempt: term.Text_Buffer
			testing.expect(t,prepare_grid(&a,&attempt,44,8) && a == frozen)
			old, _ := retained_row(&a,-1)
			anchor, _ := retained_row(&attempt,-attempt.history.back)
			testing.expect(t,attempt.history.back == 0 && term.row_text(anchor) == lines[4][44:] &&
			               term.row_text(old) == lines[4][55:])
		}
		testing.expect(t,term.scroll_rows(&a,100))
		testing.expect(t,b == peer)
	}
	test_resize(t,&g,&a,narrow,accept=false)
	check_reflow_rows(t,&a,lines,23,true)
	sample_edit(t,&a,"new text",2)
	lines[len(lines)-1] = SHELL_PREFIX+"new text"
	// A shorter edit leaves the prompt in place. Only the reviewed
	// snapshot borrows the newly free bottom row.
	check_reflow_rows(t,&a,lines,2,true,unused=1)
	testing.expect(t,term.scroll_rows(&a,-100))
	check_reflow_rows(t,&a,lines,2,false,unused=1)
	testing.expect(t,b == peer)

	// The long edit still permits one reviewed row at 44 columns. At
	// 32 the separator and history would hide part of the live draft.
	segment :: "0123456789012345678901234567890123456789012345678901234"
	long :: segment+segment+segment+segment
	sample_edit(t,&a,long,100)
	lines[len(lines)-1] = SHELL_PREFIX+long
	testing.expect(t,term.scroll_rows(&a,100))
	check_reflow_rows(t,&a,lines,100,true)
	test_resize(t,&g,&a,narrow)
	check_reflow_rows(t,&a,lines,100,false)
	testing.expect(t,!term.scroll_rows(&a,1))
	test_resize(t,&g,&a,original)
	check_reflow_rows(t,&a,lines,100,false)
	testing.expect(t,b == peer)
}

@(test)
terminal_resize_rejects_unsafe_sizes_and_cancelled_proposals :: proc(t: ^testing.T) {
	a := test_grid_doc()
	sample_write(t,&a,SHELL_PREFIX)
	sample_edit(t,&a,"unsent",3)
	start := protocol.Rect{10,10,660,344}
	g,ok := start_geometry(10,7,{1280,800},start)
	before := a
	testing.expect(t,ok && !preview_geometry(&g,{10,10,1280,344},true))
	// A short edit would fit 32 by 8, but the full command plus prompt
	// would not. A refusal must leave the existing grant usable.
	testing.expect(t,preview_geometry(&g,{10,10,496,344},true))
	refused,sent := next_geometry(&g,{1,true,true})
	next: term.Text_Buffer
	testing.expect(t,prepare_grid(&a,&next,44,8) && next == a)
	flow := term.Text_Buffer{revision=1,layout=.Flow,rows=16}
	testing.expect(t,!prepare_grid(&flow,&next,32,9) && flow.layout == .Flow)
	testing.expect(t,sent && !prepare_grid(&a,&next,32,8) && reject_geometry(&g,refused))
	testing.expect(t,a == before && g.confirmed == start && g.desired == start)
	testing.expect(t,!prepare_grid(&a,&next,201,8) && !prepare_grid(&a,&next,44,65))
	testing.expect(t,!prepare_grid(&a,&next,0,9) && !prepare_grid(&a,&a,32,9))
	testing.expect(t,a == before)

	// Escape after preparation but before staging. The revoked offer
	// cannot carry the previous draft over a newer edit.
	narrow := protocol.Rect{10,10,496,372}
	testing.expect(t,preview_geometry(&g,narrow,false))
	offer,active := next_geometry(&g,{2,true,true})
	testing.expect(t,active && prepare_grid(&a,&next,32,9))
	sample_edit(t,&a,"edited during drag",9)
	edited := a
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t,escape_geometry(&g) && g.revoked)
	testing.expect(t,!stage_geometry(&g,offer,{496,372},ticket) && reject_geometry(&g,offer))
	testing.expect(t,a == edited && next.revision == edited.revision && g.confirmed == start && g.desired == start)
	check_reflow_rows(t,&a,[]string{SHELL_PREFIX+"edited during drag"},9,false)

	// Exercise the complete edit budget at the new size and on restore.
	draft: [protocol.LINE_MAX]u8
	for &c, i in draft { c = 'a'+u8(i%26) }
	sample_edit(t,&a,string(draft[:]),0)
	line: [len(SHELL_PREFIX)+protocol.LINE_MAX]u8
	copy(line[:],transmute([]u8)string(SHELL_PREFIX))
	copy(line[len(SHELL_PREFIX):],draft[:])
	// A delayed packet from the original dimensions cannot replace the new view.
	frozen, pending: term.Screen_Transfer
	packet: abi.Message
	term.screen_request(&packet,protocol.SCREEN_READ,&pending)
	started, _ := term.screen_reply(&frozen,&a,&packet)
	test_resize(t,&g,&a,narrow)
	check_reflow_rows(t,&a,[]string{string(line[:])},0,false)
	view: term.Text_Buffer
	read_grid(t,&a,&view)
	saved_view := view
	accepted, _ := term.accept_screen(&pending,&view,&packet)
	testing.expect(t,started && !accepted && view == saved_view)
	sample_edit(t,&a,string(draft[:]),len(draft))
	test_resize(t,&g,&a,start)
	check_reflow_rows(t,&a,[]string{string(line[:])},len(draft),false)
	a.revision = max(u64)
	before = a
	testing.expect(t,!prepare_grid(&a,&next,32,9) && a == before)
}

@(test)
terminal_resize_preserves_graphemes_and_rejects_lost_history :: proc(t: ^testing.T) {
	prefix :: "0123456789012345678901234567890"
	wide :: "界e\u0301x"
	a := test_grid_doc()
	sample_write(t,&a,prefix+wide+"\r\n\n"+SHELL_PREFIX)
	sample_edit(t,&a,"draft",2)
	next, restored, view: term.Text_Buffer
	testing.expect(t,prepare_grid(&a,&next,32,9))
	read_grid(t,&next,&view)
	for text, i in ([]string{prefix,wide,"",SHELL_PREFIX+"draft"}) {
		testing.expect(t,term.row_text(&view.lines[i]) == text && view.lines[i].continued == (i == 1))
	}
	x,y,valid := term.line_position(view.lines[:],view.column,view.row,view.cursor_back)
	testing.expect(t,valid && x == 11 && y == 3)
	testing.expect(t,prepare_grid(&next,&restored,44,8))
	testing.expect(t,restored.revision == a.revision+2 && restored.edit_length == 5 &&
	               term.same_content(&a,restored.lines[:],restored.column,restored.row,restored.cursor_back))

	// The ring has turned. Narrowing all retained lines would discard
	// some of them. A refused resize must not act like fresh output.
	a = test_grid_doc()
	for i in 0..<65 {
		id := [2]u8{'0'+u8(i/10),'0'+u8(i%10)}
		sample_write(t,&a,string(id[:]))
		sample_write(t,&a,prefix+"abcdef\n")
	}
	sample_write(t,&a,SHELL_PREFIX)
	sample_edit(t,&a,"keep",1)
	before := a
	testing.expect(t,a.history.count == 56 && a.history.next != 0)
	testing.expect(t,!prepare_grid(&a,&next,32,9) && a == before)
	testing.expect(t,prepare_grid(&a,&next,55,7) && next.history.count == 57)
	testing.expect(t,prepare_grid(&next,&restored,44,8) && restored.history.count == 56)
	for i in 0..<63 {
		line,soft := retained_row(&restored,i-56)
		id := [2]u8{'0'+u8((i+2)/10),'0'+u8((i+2)%10)}
		testing.expect(t,!soft && line.size == 39 && term.row_text(line)[:2] == string(id[:]) && term.row_text(line)[2:] == prefix+"abcdef")
	}
	read_grid(t,&restored,&view)
	testing.expect(t,term.row_text(&view.lines[7]) == SHELL_PREFIX+"keep" && view.cursor_back == 3)
}
