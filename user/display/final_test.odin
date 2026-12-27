#+build !freestanding
package display

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
only_the_new_complete_job_can_fill_after_worker_replacement :: proc(t: ^testing.T) {
	state: Final_State
	old := protocol.Frame_Id{4,2,71}
	fresh := protocol.Frame_Id{5,2,72}
	backing := [6]u32{0,0,99,0,0,99}
	s := Scanout{{2,2,3,abi.BGRX},backing[:]}
	src := [4]protocol.RGB{{1,2,3},{4,5,6},{7,8,9},{10,11,12}}
	testing.expect(t,arm_image(&state,old) && fill_image(&state,old,&s,src[:]))
	testing.expect(t,!arm_image(&state,old) && !fill_image(&state,old,&s,src[:]))
	testing.expect(t,arm_image(&state,fresh) && !state.filled)
	retained := backing
	src[0],src[3] = src[3],src[0]
	testing.expect(t,!arm_image(&state,{4,2,73}) && !arm_image(&state,{5,1,73}))
	testing.expect(t,!fill_image(&state,old,&s,src[:]) && !fill_image(&state,fresh,&s,src[:3]))
	testing.expect(t,backing == retained && !state.filled && state.last == fresh)
	testing.expect(t,fill_image(&state,fresh,&s,src[:]) && state.filled)
	testing.expect(t,backing == [6]u32{0x0a0b0c,0x040506,99,0x070809,0x010203,99})
}
