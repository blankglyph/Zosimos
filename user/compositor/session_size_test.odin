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
