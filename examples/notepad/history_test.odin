#+build !freestanding
package notepad

import "base:runtime"
import "core:testing"
import "os:protocol"

ctrl :: proc(m: ^Editor, letter: u8) {
	// Text commands can follow editing in the same, not yet painted batch.
	key(m,letter,false,protocol.KEY_CONTROL)
}

@(test)
cut_refusal :: proc(t: ^testing.T) {
	h: History
	h.entries.allocator = runtime.nil_allocator()
	m := Editor{history=&h}
	doc,ok := decode([]u8{'a','b','\n','c'})
	open_text(&m,doc,.Edit)
	edit_key(&m,2,true)
	ctrl(&m,'c')
	ctrl(&m,'a')
	before := m
	ctrl(&m,'x')
	testing.expect(t,ok && status(&m) == NO_MEMORY && h.cursor == 0 && len(h.entries) == 0)
	m.notice,m.refused = "",.None
	testing.expect(t,m == before && m.clip.length == 1 && m.clip.bytes[0]=='c')
	h.entries.allocator = context.allocator
	defer delete(h.entries)
	ctrl(&m,'x')
	testing.expect(t,m.dirty && m.text == {} && m.clip.length == 4 && h.cursor == 1)
	ctrl(&m,'z')
	testing.expect(t,!m.dirty && m.text == doc && m.place.anchor == 0)
	ctrl(&m,'v')
	testing.expect(t,!m.dirty && m.place.anchor == 4 && h.cursor == 0)
	ctrl(&m,'y')
	testing.expect(t,m.dirty && m.text == {})
}

@(test)
bounded_history :: proc(t: ^testing.T) {
	h: History
	h.entries.allocator = context.allocator
	defer delete(h.entries)
	m := Editor{history=&h,access=.Edit}
	for i in 0..<150 { edit_key(&m,'a'+u8(i%26)) }
	last := m.text
	testing.expect(t,cap(h.entries)==HISTORY_LIMIT && h.used==HISTORY_LIMIT)
	for i in 0..<HISTORY_LIMIT+2 { ctrl(&m,'z') }
	testing.expect(t,m.text.length==150-HISTORY_LIMIT && h.cursor==0)
	for i in 0..<HISTORY_LIMIT+2 { ctrl(&m,'y') }
	testing.expect(t,m.text==last && h.cursor==HISTORY_LIMIT)
	// Leave more than one redo entry. The new edit overwrites one
	// slot and must also make the untouched tail unreachable.
	for i in 0..<3 { ctrl(&m,'z') }
	edit_key(&m,'!')
	branch := m.text
	ctrl(&m,'y')
	testing.expect(t,m.text==branch && branch.length==148 && branch.bytes[147]=='!')
	testing.expect(t,h.cursor==HISTORY_LIMIT-2 && h.used==h.cursor)
	ctrl(&m,'z')
	open_text(&m,{},.Edit)
	ctrl(&m,'y')
	ctrl(&m,'z')
	testing.expect(t,!m.dirty && m.text=={} && h.used==0)
}

@(test)
paste_limits :: proc(t: ^testing.T) {
	h: History
	h.entries.allocator = context.allocator
	defer delete(h.entries)
	m := Editor{history=&h,access=.Edit}
	for i in 0..<256 { edit_key(&m,'x') }
	ctrl(&m,'a')
	ctrl(&m,'c')
	key(&m,protocol.KEY_ESCAPE,true)
	edit_key(&m,2,true)
	before := m
	cursor,start := h.cursor,h.start
	ctrl(&m,'v')
	testing.expect(t,status(&m)=="Full at 256 bytes" && h.cursor==cursor && h.start==start)
	m.notice,m.refused = "",.None
	testing.expect(t,m==before)
	ctrl(&m,'z')
	testing.expect(t,m.text.length==255)
	ctrl(&m,'a')
	ctrl(&m,'v')
	testing.expect(t,m.text.length==256 && m.text.bytes==before.text.bytes)
	ctrl(&m,'z')
	testing.expect(t,m.text.length==255 && m.place.anchor==0 && m.text.caret==255)
}

@(test)
snapshot_and_branch :: proc(t: ^testing.T) {
	h: History
	h.entries.allocator = context.allocator
	defer delete(h.entries)
	m := Editor{history=&h,access=.Edit}
	edit_key(&m,'a')
	testing.expect(t,activate(&m,.Button))
	sent := m.text
	for k in "bcd" { edit_key(&m,u8(k)) }
	edit_key(&m,2,true)
	before := m
	h.entries.allocator = runtime.nil_allocator()
	edit_key(&m,'x')
	h.entries.allocator = context.allocator
	testing.expect(t,status(&m)==NO_MEMORY && h.cursor==4 && h.used==4)
	m.notice,m.refused = "",.None
	testing.expect(t,m==before && sent.length==1 && sent.bytes[0]=='a')
	ctrl(&m,'z')
	ctrl(&m,'y')
	testing.expect(t,m.text.length==4 && m.saving)
	m.base,m.saving = sent,false
	for i in 0..<3 { ctrl(&m,'z') }
	testing.expect(t,!m.dirty && m.text==sent)
	ctrl(&m,'z')
	testing.expect(t,m.dirty && m.text=={})
	ctrl(&m,'y')
	testing.expect(t,!m.dirty && m.text==sent)
}

@(test)
read_only_reselection :: proc(t: ^testing.T) {
	h: History
	h.entries.allocator = context.allocator
	defer delete(h.entries)
	m := Editor{history=&h,access=.Edit}
	edit_key(&m,'a')
	edit_key(&m,'b')
	ctrl(&m,'z')
	ctrl(&m,'a')
	ctrl(&m,'c')
	m.access = .Read
	for key in "zyxv" {
		before := m
		ctrl(&m,u8(key))
		testing.expect(t,m.text == before.text && m.place == before.place && h.cursor == 1 && h.used == 2 && m.clip == before.clip)
		testing.expect(t,status(&m) == "Read only. File unchanged")
	}
	m.access = .Edit
	ctrl(&m,'y')
	testing.expect(t,m.text.length == 2 && h.cursor == 2)
}
