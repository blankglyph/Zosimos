#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"
import term "os:terminal"

@(test)
size_receipt_preserves_newer_edits :: proc(t: ^testing.T) {
	doc := test_grid_doc()
	sample_write(t,&doc,SHELL_PREFIX)
	sample_edit(t,&doc,"first",3)
	g: Grid_Sizes
	frozen: term.Screen_Transfer
	m: abi.Message
	rc,_ := grid_command(&g,&doc,{op=.Bind})
	testing.expect(t,rc == 0)
	rc,_ = grid_command(&g,&doc,{.Offer,g.serial,0,{1152,768}})
	testing.expect(t,rc == abi.NO_SPACE && g.offer == {})
	rc,_ = grid_command(&g,&doc,{.Offer,g.serial,0,{795,372}})
	testing.expect(t,rc == 0 && freeze_grid(&g,&doc,&frozen,false,&m))
	old := g.snapshot
	sample_edit(t,&doc,"before",2)
	rc,_ = grid_command(&g,&doc,old)
	testing.expect(t,rc == abi.CANCELLED && freeze_grid(&g,&doc,&frozen,false,&m))
	request := g.snapshot
	rc,_ = grid_command(&g,&doc,request)
	testing.expect(t,rc == 0)
	forged := request
	forged.op, forged.snapshot = .Apply,old.snapshot
	rc,_ = grid_command(&g,&doc,forged)
	testing.expect(t,rc == abi.CANCELLED && g.active == protocol.GRID_DEFAULT)
	sample_edit(t,&doc,"after",4)
	request.op = .Apply
	status, dirty := grid_command(&g,&doc,request)
	testing.expect(t,status == 0 && dirty && doc.columns == 55 && doc.edit_length == 5 &&
	               doc.cursor_back == 1 && term.row_text(&doc.lines[0]) == SHELL_PREFIX+"after")
	rc,_ = grid_command(&g,&doc,request)
	testing.expect(t,rc == abi.CANCELLED)
}

@(test)
paired_snapshot_retains_every_visible_row :: proc(t: ^testing.T) {
	columns, rows := term.dimensions({1024,protocol.GRID_MAX[1]})
	doc := term.Text_Buffer{columns=columns,rows=rows,revision=1,row=rows-1,column=columns}
	testing.expect(t,rows == PAIRED_ROWS)
	for &line,i in doc.lines[:rows] {
		line.size = columns
		for &b in line.bytes[:columns] { b = u8('a'+i) }
	}
	pending: term.Screen_Transfer
	frozen: term.Screen_Rows(PAIRED_ROWS)
	view := term.Text_Buffer{columns=columns,rows=rows}
	m: abi.Message
	for i in 0..<rows {
		term.screen_request(&m,18,&pending)
		ok,began := term.screen_reply(&frozen,&doc,&m)
		valid,done := term.accept_screen(&pending,&view,&m)
		testing.expect(t,ok && began == (i == 0) && valid)
		if i == 0 { doc.lines[rows-1].bytes[0] = 'X' }
		if done { break }
	}
	testing.expect(t,pending.last_id == 1 && view.lines[rows-1].bytes[0] == u8('a'+rows-1))
	doc.rows += 1
	term.screen_request(&m,18,&pending)
	ok,_ := term.screen_reply(&frozen,&doc,&m)
	testing.expect(t,!ok && frozen.header.id == 1)
}
