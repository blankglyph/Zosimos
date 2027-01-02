#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(test)
close_shortcut_requires_the_live_selected_application :: proc(t: ^testing.T) {
	k := Keyboard{target=CLIENT_INDEX+1,revision=84}
	event := protocol.Window_Event{epoch=3,active=1}
	allowed :: proc(k: ^Keyboard, e: ^protocol.Window_Event) -> bool {
		return can_reselect_for_close(k,7,7,3,e,true,52,11)
	}
	testing.expect(t,allowed(&k,&event))
	testing.expect(t,!can_reselect_for_close(&k,0,0,3,&event,true,52,11))
	testing.expect(t,!can_reselect_for_close(&k,6,7,3,&event,true,52,11))
	testing.expect(t,!can_reselect_for_close(&k,7,7,2,&event,true,52,11))
	testing.expect(t,!can_reselect_for_close(&k,7,7,3,&event,false,52,11))
	testing.expect(t,!can_reselect_for_close(&k,7,7,3,&event,true,0,11))
	testing.expect(t,!can_reselect_for_close(&k,7,7,3,&event,true,52,max(u64)))
	event.close = 11
	testing.expect(t,!allowed(&k,&event))
	event.close,event.active = 0,0
	testing.expect(t,!allowed(&k,&event))
	event.active,k.target = 1,1
	testing.expect(t,!allowed(&k,&event))
	k.target,k.revision = CLIENT_INDEX+1,u64(max(int))-2
	testing.expect(t,!allowed(&k,&event))
}

@(test)
renewed_close_suppresses_old_input_until_the_exact_cue :: proc(t: ^testing.T) {
	surfaces: [CLIENT_INDEX+1]Surface
	f: [len(surfaces)]Copy_Frame
	surfaces[CLIENT_INDEX].visible = true
	k := Keyboard{target=CLIENT_INDEX+1,revision=91}
	k.held[21],k.count = true,1
	f[CLIENT_INDEX].published = 32
	cancel_selection(f[:])
	testing.expect(t,change_focus(&k,surfaces[:],0))
	testing.expect(t,k.target == 0 && !k.held[21] && k.count == 0 && k.cancel[CLIENT_INDEX])
	selection := prepare_selection(&k,f[:],CLIENT_INDEX+1)
	testing.expect(t,selection == 93 && k.target == 0)
	cue := Retained_Cue{u64(selection),32}
	testing.expect(t,!confirm_retained({91,32},&k,&f[CLIENT_INDEX],true))
	testing.expect(t,!confirm_retained({93,31},&k,&f[CLIENT_INDEX],true))
	testing.expect(t,!confirm_retained(cue,&k,&f[CLIENT_INDEX],false))
	testing.expect(t,k.target == 0 && confirm_retained(cue,&k,&f[CLIENT_INDEX],true))
	testing.expect(t,change_focus(&k,surfaces[:],CLIENT_INDEX+1))
	testing.expect(t,k.revision == 94 && !confirm_retained(cue,&k,&f[CLIENT_INDEX],true))
}
