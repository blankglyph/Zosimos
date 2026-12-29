#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

// Reach the resolver through the production input service and verify receipts.
@(test)
delivery_at_client_minimum :: proc(t: ^testing.T) {
	m := new(Mixed)
	defer free(m)
	for test in ([?]struct { local: Point, frame: bool }{
		{{100,39},true}, {{100,40},false}, {{3,104},true}, {{4,104},false},
		{{643,104},false}, {{644,104},true}, {{120,423},false}, {{120,424},true},
	}) {
		mixed_scene(m,{{0,0,652,316},{700,0,660,344},{400,400,648,428}},{2,0,1})
		rest_at(m,{400+test.local[0],400+test.local[1]})
		services := [3]Input_Service{{generation=3},{generation=4},{generation=5,active=true,focused=true}}
		g := Input_Group{desktop=1,scene=1,targets=services[:],selected=2}
		p: Point_Stream
		msg := abi.Message{op=protocol.POINTER_READ}
		testing.expect(t,accept_points(&p,0,&msg,10,&g))
		pair := [2]protocol.Pointer_Change{{1,protocol.POINTER_LEFT,1},{1,protocol.POINTER_LEFT,0}}
		msg.length = size_of(pair)
		copy(msg.bytes[:],(cast(^[size_of(pair)]u8)&pair)[:])
		testing.expect(t,accept_points(&p,0,&msg,11,&g))
		q: Point_Question
		r: Point_Receipt
		testing.expect(t,ask_scene(&p,&g,12,&q) && q.count == 2)
		testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,1,&q,&m.reply,Window_Menu{focus=3}))
		testing.expect(t,finish_points(&p,&g,&m.reply,13,&r))
		testing.expectf(t,r.clicks == (0 if test.frame else 1) && r.frames == (1 if test.frame else 0) && r.ticket == q.ticket,
						"at %v, receipt %v",test,r)
		testing.expect(t,p.count == 0 && !p.buttons[0] && !finish_points(&p,&g,&m.reply,14,&r))
	}
}

@(test)
later_order_only_blocks_a_changed_target :: proc(t: ^testing.T) {
	m := new(Mixed)
	defer free(m)
	mixed_scene(m,{{100,100,660,344},{200,150,660,344},{300,200,648,428}},{0,1,2})
	m.scene.next = {0,2,1}
	m.scene.later = {2,0,1}
	m.scene.reordering = true
	for wheel in ([2]bool{false,true}) {
		testing.expect(t,mixed_action(t,m,{380,320},20,wheel).slot == 0)
		testing.expect(t,mixed_action(t,m,{245,330},20,wheel).slot == 1)
	}
	m.scene.later = m.scene.next
	testing.expect(t,mixed_action(t,m,{380,320},21).slot == 1)
}

@(test)
unknown_owner_only_falls_back_in_a_pair :: proc(t: ^testing.T) {
	m := new(Mixed)
	defer free(m)
	mixed_scene(m,{{100,100,660,344},{200,150,660,344},{300,200,648,428}},{0,1,2})
	m.scene.header = 40
	m.scene.owners[0] = .None
	testing.expect(t,mixed_action(t,m,{120,139},20).slot == 0)
	m.scene.windows.ids[2] = 0
	m.scene.surfaces = m.surfaces[:2]
	r := mixed_action(t,m,{120,139},21)
	testing.expect(t,r.slot == 1 && r.hit.frame)
}
@(test)
client_room_and_pickup :: proc(t: ^testing.T) {
	s := Input_Service{generation=17,active=true,focused=true,slot=CLIENT_INDEX}
	prefix: [64]u8
	#assert(len(prefix) == len(protocol.Window_Event{}.keys) && len(prefix) == len(s.bytes))
	for i in 0..<64 { queue_input(&s,u8(32+i),false) }
	testing.expect(t,stage_client_keys(&s,prefix[:61]) == 61)
	queue_input(&s,'z',false)
	testing.expect(t,stage_client_keys(&s,prefix[61:]) == 3)
	testing.expect(t,s.staged == 64 && s.count == 1 && stage_client_keys(&s,prefix[:]) == 0)
	for ch,i in prefix { testing.expect(t,ch == u8(32+i)) }
	queue_input(&s,'z',true)
	testing.expect(t,s.count == 1)
	s.staged_click = true
	testing.expect(t,!claim_client_input(&s,16,64,true))
	testing.expect(t,!claim_client_input(&s,17,63,true))
	testing.expect(t,!claim_client_input(&s,17,64,false))
	testing.expect(t,claim_client_input(&s,17,64,true))
	testing.expect(t,!claim_client_input(&s,17,64,true))
	testing.expect(t,stage_client_keys(&s,prefix[:]) == 1 && prefix[0] == 'z')
	testing.expect(t,current_client_input(&s,17) && !current_client_input(&s,0))
	testing.expect(t,claim_client_input(&s,17,1,false))
	testing.expect(t,refresh_target(&s,18))
	testing.expect(t,!current_client_input(&s,17) && current_client_input(&s,18))
	cancel_input(&s)
	testing.expect(t,!current_client_input(&s,18))
}

@(test)
client_loss_retires_both_queues :: proc(t: ^testing.T) {
	s := Input_Service{generation=9,active=true,focused=true,slot=CLIENT_INDEX}
	for _ in 0..<64 { queue_input(&s,'a',false) }
	e: protocol.Window_Event
	testing.expect(t,stage_client_keys(&s,e.keys[:]) == 64)
	for _ in 0..<63 { queue_input(&s,'b',false) }
	queue_input(&s,13,false)
	s.keys.held[30],s.repeating,s.due,s.staged_click = true,30,1,true
	queue_input(&s,'c',false)
	testing.expect(t,s.lost && s.action == .Input_Lost && !s.active && s.changed)
	testing.expect(t,s.count == 0 && s.staged == 0 && !s.staged_click)
	testing.expect(t,s.repeating == 0 && s.due == 0 && !s.keys.held[30])
	testing.expect(t,!claim_client_input(&s,9,64,true))
	testing.expect(t,!current_client_input(&s,9))
	repeat_input(&s,2)
	testing.expect(t,stage_client_keys(&s,e.keys[:]) == 0)
	testing.expect(t,bind_input(&s,10,true) && !s.active)
	s.reactivate = true
	testing.expect(t,bind_input(&s,11,true) && s.active)
	input_key(&s,{9,{28,1}},3)
	testing.expect(t,s.count == 0)
	queue_input(&s,'x',false)
	testing.expect(t,stage_client_keys(&s,e.keys[:]) == 1 && e.keys[0] == 'x')
	testing.expect(t,!claim_client_input(&s,9,1,false))
	testing.expect(t,claim_client_input(&s,11,1,false))
}
