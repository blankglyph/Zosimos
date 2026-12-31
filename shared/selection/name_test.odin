#+build !freestanding
package selection

import "core:testing"
import "os:protocol"

@(test)
field_rejects_unseen_suffix_until_an_actual_correction :: proc(t: ^testing.T) {
	f: Field
	for i in 0..<255 { edit(&f,'a') }
	testing.expect(t,submit(&f))
	edit(&f,'x')
	edit(&f,5)
	edit(&f,4)
	testing.expect(t,!submit(&f) && f.at == 255 && f.error == .Overflow)
	edit(&f,1)
	edit(&f,4)
	edit(&f,'z')
	testing.expect(t,submit(&f) && f.name.count == 255 && f.name.bytes[0] == 'z')
	edit(&f,8)
	edit(&f,'/')
	testing.expect(t,!submit(&f) && f.error == .Invalid)
	edit(&f,8)
	testing.expect(t,submit(&f))
}

@(test)
field_preserves_utf8_and_distinguishes_literal_escape_sequences :: proc(t: ^testing.T) {
	f: Field
	testing.expect(t,assign(&f.name,"é \\x20"))
	buf: Label
	s,caret := label(&buf,&f.name,2)
	testing.expect_value(t,s,"\\xC3\\xA9_\\x20\\x5Cx20")
	testing.expect_value(t,caret,8)
	edit(&f,6)
	testing.expect_value(t,f.at,2)
	edit(&f,2)
	edit(&f,4)
	testing.expect_value(t,value(&f.name)," \\x20")
	old := f.name
	testing.expect(t,!assign(&f.name,"..") && !assign(&f.name,"a/b") && f.name == old)
}

@(test)
every_review_byte_is_reachable :: proc(t: ^testing.T) {
	q: Name
	q.count = 255
	for &b in q.bytes { b = ' ' }
	buf: Label
	text,_ := label(&buf,&q)
	testing.expect_value(t,len(text),1020)
	offset := 0
	for i in 1..=29 {
		review_key(&offset,35,len(text),protocol.KEY_PAGE_DOWN)
		testing.expect_value(t,offset,35*i)
	}
	review_key(&offset,35,len(text),6)
	testing.expect_value(t,offset,1015)
	for i in 0..<30 { review_key(&offset,35,len(text),2) }
	testing.expect_value(t,offset,0)
}
