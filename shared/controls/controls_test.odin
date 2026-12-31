#+build !freestanding
package controls

import "core:testing"

@(test)
one_release :: proc(t: ^testing.T) {
	button := Item{3,52,.Button,{100,0,80,36},"Save",true}
	for i in 0..<7 {
		p: Press
		testing.expect(t,!click(&p,4,button,button,true,false))
		live := button
		seq: u64 = 4
		switch i {
		case 0: live.action += 1
		case 1: live.key += 1
		case 2: live.label = "Discard"
		case 3: live.enabled = false
		case 4: live.box.x += 1
		case 5: seq += 1
		}
		testing.expect(t,click(&p,seq,button,live,false,true) == (i == 6))
		testing.expect(t,p == {} && !click(&p,4,button,button,false,true))
	}
}

@(test)
bounded_description :: proc(t: ^testing.T) {
	for duplicate in ([]bool{true,false}) {
		f: Frame
		for i in 1..=len(f.items) {
			add(&f,{u16(i),1,.Button,{10*i,0,10,40},"",true})
		}
		testing.expect(t,hit(&f,10,10).key == 1 && hit(&f,9,10) == {})
		testing.expect(t,next(&f,1,true)==8 && next(&f,8,false)==1)
		if duplicate { f.count -= 1 }
		add(&f,{1 if duplicate else 9,2,.Button,{10,0,10,40},"",true})
		testing.expect(t,f.failed && hit(&f,10,10) == {} && find(&f,1)=={} && next(&f,5,false)==5)
	}
}

@(test)
logical_scroll :: proc(t: ^testing.T) {
	bytes := [9]u8{'a','b','c','d','\n','e','f','g','h'}
	source := bytes
	box := Rect{0,0,50+3*CW,2*PAD+2*STEP}
	pos: [10]Position
	_,ok := measure(box,bytes[:],0,pos[:9])
	testing.expect(t,!ok && bytes == source)
	l,valid := measure(box,bytes[:],0,pos[:])
	testing.expect(t,valid && pos[3] == Position{0,1} && pos[4]==Position{1,1} && pos[9]==Position{1,3})
	s := Selection{anchor=2}
	reveal(l,&s,9)
	testing.expect(t,s.first==5 && s.anchor==2)
	pos = {}
	l,valid = measure(box,bytes[:],s.first,pos[:])
	testing.expect(t,valid && l.top == 2 && pick(l,INSET,PAD) == 5 && pick(l,1000,500)==9)
	scroll(l,&s,-1)
	testing.expect(t,s.first == 3 && bytes==source)
}
