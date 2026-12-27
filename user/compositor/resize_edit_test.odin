#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"
import "os:render"
import term "os:terminal"

@(private)
Edit_Trial :: struct {
	g: Window_Geometry,
	doc, peer, saved_peer: term.Text_Buffer,
	plan: Grid_Plan,
}

@(private)
ORIGINAL_GRID :: protocol.Rect{10,10,660,344}
@(private)
NARROW_GRID :: protocol.Rect{10,10,496,372}
@(private)
DRAFT_A :: "alpha with two  spaces, a wrap and a final space "
@(private)
DRAFT_B :: "bravo with two  spaces, a wrap and a final space "
@(private)
DRAFT_C :: "gamma with two  spaces, a wrap and a final space "

@(private)
start_edits :: proc(t: ^testing.T, f: ^Edit_Trial) {
	ok: bool
	f.g,ok = start_geometry(10,7,{1280,800},ORIGINAL_GRID)
	f.doc,f.peer = test_grid_doc(),test_grid_doc()
	sample_write(t,&f.peer,"private peer\n"+SHELL_PREFIX)
	sample_edit(t,&f.peer,"do not replace",3)
	f.saved_peer = f.peer
	sample_write(t,&f.doc,"first\n\n01234567890123456789012345678901234567890123\n"+
	                       "a long line that wraps across the boundary with live rows  \n4\n5\n6\n7\n8\n"+SHELL_PREFIX)
	sample_edit(t,&f.doc,DRAFT_A,23)
	testing.expect(t,ok && term.scroll_rows(&f.doc,100))
}

// Compare the real snapshot with the earlier independent ASCII reference.
// The caller supplies the intended text, never the prepared document.
@(private)
check_edits :: proc(t: ^testing.T, f: ^Edit_Trial, draft: string, cursor: int, narrow: bool, pinned := true, prepared := false) {
	lines := []string{"first","","01234567890123456789012345678901234567890123",
	                  "a long line that wraps across the boundary with live rows  ","4","5","6","7","8",draft}
	testing.expect(t,f.peer == f.saved_peer)
	doc := &f.plan.prepared if prepared else &f.doc
	testing.expect(t,doc.columns == (32 if narrow else 44) && doc.rows == (9 if narrow else 8))
	check_reflow_rows(t,doc,lines,cursor,pinned)
}

@(private)
offer_resize :: proc(t: ^testing.T, f: ^Edit_Trial, area := NARROW_GRID) -> render.Output_Ticket {
	g := &f.g
	testing.expect(t,preview_geometry(g,area,false))
	change,ok := next_geometry(g,{g.last_offer+1,true,true})
	testing.expect(t,ok && prepare_resize(&f.plan,g,&f.doc))
	return {g.generation,g.last_output+1,{1,2,change.serial}}
}

@(test)
resize_reprepares_after_an_edit_before_submission :: proc(t: ^testing.T) {
	f: Edit_Trial
	start_edits(t,&f)
	sample_edit(t,&f.doc,DRAFT_B,7)
	ticket := offer_resize(t,&f)
	testing.expect(t,f.plan.source == f.doc)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_B,7,true,prepared=true)
	sample_edit(t,&f.doc,DRAFT_C,23)
	testing.expect(t,f.plan.prepared.revision == f.doc.revision && f.plan.prepared != f.doc)
	testing.expect(t,!stage_resize(&f.plan,&f.g,&f.doc,ticket) && f.g.pending == {})
	check_edits(t,&f,SHELL_PREFIX+DRAFT_C,23,false)
	testing.expect(t,prepare_resize(&f.plan,&f.g,&f.doc))
	ticket.frame.sequence += 1
	testing.expect(t,stage_resize(&f.plan,&f.g,&f.doc,ticket))
	testing.expect(t,finish_resize(&f.plan,&f.g,&f.doc,ticket,true) == .Applied)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_C,23,true)
	sample_edit(t,&f.doc,DRAFT_A,4)
	testing.expect(t,finish_resize(&f.plan,&f.g,&f.doc,ticket,true) == .Ignored)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_A,4,true)
}

@(test)
delayed_resize_must_keep_the_newer_edit :: proc(t: ^testing.T) {
	f: Edit_Trial
	start_edits(t,&f)
	ticket := offer_resize(t,&f)
	testing.expect(t,stage_resize(&f.plan,&f.g,&f.doc,ticket))
	sample_edit(t,&f.doc,DRAFT_B,23)
	live := f.doc
	testing.expect(t,live.revision == f.plan.prepared.revision)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_A,23,true,prepared=true)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_B,23,false)
	stale := ticket
	stale.frame.sequence += 1
	testing.expect(t,finish_resize(&f.plan,&f.g,&f.doc,stale,true) == .Ignored)
	testing.expect(t,finish_resize(&f.plan,&f.g,&f.peer,ticket,true) == .Ignored)
	testing.expect(t,!prepare_resize(&f.plan,&f.g,&f.doc) && f.g.pending == ticket && f.doc == live)
	testing.expect(t,finish_resize(&f.plan,&f.g,&f.doc,ticket,true) == .Redraw)
	testing.expect(t,f.g.confirmed == NARROW_GRID && f.doc.revision == live.revision+1)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_B,23,true)
}

@(test)
resize_escape_and_refusal_keep_intervening_edits :: proc(t: ^testing.T) {
	f: Edit_Trial
	start_edits(t,&f)
	ticket := offer_resize(t,&f)
	sample_edit(t,&f.doc,DRAFT_B,13)
	testing.expect(t,escape_geometry(&f.g) && reject_geometry(&f.g,f.plan.offer))
	testing.expect(t,!stage_resize(&f.plan,&f.g,&f.doc,ticket))
	check_edits(t,&f,SHELL_PREFIX+DRAFT_B,13,false)
	ticket = offer_resize(t,&f)
	testing.expect(t,stage_resize(&f.plan,&f.g,&f.doc,ticket))
	sample_edit(t,&f.doc,DRAFT_C,16)
	live := f.doc
	testing.expect(t,finish_resize(&f.plan,&f.g,&f.doc,ticket,false) == .Refused)
	testing.expect(t,f.g.confirmed == ORIGINAL_GRID && f.doc == live)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_C,16,false)

	// A submitted switch may land after Escape. Reconcile it first,
	// then use normal admission for the original dimensions.
	ticket = offer_resize(t,&f)
	testing.expect(t,stage_resize(&f.plan,&f.g,&f.doc,ticket) && escape_geometry(&f.g))
	sample_edit(t,&f.doc,DRAFT_A,1)
	testing.expect(t,term.scroll_rows(&f.doc,-100))
	testing.expect(t,finish_resize(&f.plan,&f.g,&f.doc,ticket,true) == .Redraw)
	testing.expect(t,f.g.confirmed == NARROW_GRID && f.g.desired == ORIGINAL_GRID)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_A,1,true,false)
	test_resize(t,&f.g,&f.doc,ORIGINAL_GRID)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_A,1,false,false)
}

@(test)
resize_never_restores_a_retired_suffix_or_wraps_revision :: proc(t: ^testing.T) {
	f: Edit_Trial
	start_edits(t,&f)
	sample_edit(t,&f.doc,DRAFT_A,len(DRAFT_A))
	ticket := offer_resize(t,&f,{10,10,795,316})
	testing.expect(t,stage_resize(&f.plan,&f.g,&f.doc,ticket))
	rc,changed := term.finish_edit(&f.doc)
	testing.expect(t,rc == 0 && !changed && f.doc.revision == f.plan.source.revision && f.doc.edit_length == 0)
	testing.expect(t,finish_resize(&f.plan,&f.g,&f.doc,ticket,true) == .Redraw)
	testing.expect(t,f.doc.columns == 55 && f.doc.edit_length == 0 && f.peer == f.saved_peer)
	view: term.Text_Buffer
	read_grid(t,&f.doc,&view)
	testing.expect(t,term.row_text(&view.lines[view.row-1]) == (SHELL_PREFIX+DRAFT_A)[:55] &&
	                 term.row_text(&view.lines[view.row]) == (SHELL_PREFIX+DRAFT_A)[55:])

	f = {}
	start_edits(t,&f)
	f.doc.revision = max(u64)-1
	ticket = offer_resize(t,&f)
	testing.expect(t,stage_resize(&f.plan,&f.g,&f.doc,ticket))
	sample_edit(t,&f.doc,DRAFT_C,5)
	live := f.doc
	testing.expect(t,finish_resize(&f.plan,&f.g,&f.doc,ticket,true) == .Restore)
	testing.expect(t,f.g.confirmed == NARROW_GRID && f.g.pending == {} && f.doc == live)
	check_edits(t,&f,SHELL_PREFIX+DRAFT_C,5,false)
}
