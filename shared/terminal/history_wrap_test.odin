#+build !freestanding
package terminal_io

import "core:testing"
import "os:abi"
import "os:protocol"

// Both transcripts have identical physical rows, even when a double-cell
// cluster wraps short of the margin. Only the writer knows the break.
@(test)
scrolling_retains_the_difference_between_wrap_and_newline :: proc(t: ^testing.T) {
	for texts in ([][2]string{
		{"abcdEF\ng\nh\n> ","abcd\nEF\ng\nh\n> "},
		{"abc界\ng\nh\n> ","abc\n界\ng\nh\n> "},
		{"abcdEF\ng\nh\ni\n> ","abcd\nEF\ng\nh\ni\n> "},
	}) {
		docs: [2]Text_Buffer
		for text, i in texts {
			doc := &docs[i]
			doc^ = {revision=1,columns=4,rows=4,history={enabled=true}}
			testing.expect(t,write_text(doc,text) == len(text))
			testing.expect(t,!doc.lines[0].continued && scroll_rows(doc,doc.history.count))
			view: [4]Text_Row
			testing.expect(t,visible_rows(doc,view[:]) == 3)
			testing.expect(t,!view[0].continued && view[1].continued == (i == 0))
			testing.expect(t,row_text(&view[3]) == "> " && !view[3].continued)
		}
		testing.expect(t,docs[0] != docs[1])
	}
}

@(test)
review_of_an_erased_wrap_is_a_valid_snapshot :: proc(t: ^testing.T) {
	doc := Text_Buffer{revision=1,columns=4,rows=4,history={enabled=true}}
	testing.expect(t,write_text(&doc,"abcdefghijklmnopq") == 17)
	input: Queue
	m: abi.Message
	for _ in 0..<13 {
		protocol.encode_edit(&m,.Erase_Previous)
		rc, _ := session_request(&doc,&input,&m)
		testing.expect(t,rc == 0)
	}
	testing.expect(t,doc.row == 0 && doc.column == 0 && write_text(&doc,"\ng\n> ") == 5)
	testing.expect(t,scroll_rows(&doc,1))
	view := Text_Buffer{columns=4,rows=4}
	frozen, pending: Screen_Transfer
	screen_request(&m,protocol.SCREEN_READ,&pending)
	ok, _ := screen_reply(&frozen,&doc,&m)
	valid, done := accept_screen(&pending,&view,&m)
	testing.expect(t,ok && valid && done && row_text(&view.lines[0]) == "abcd")
	testing.expect(t,view.lines[1] == {} && row_text(&view.lines[3]) == "> ")
}
