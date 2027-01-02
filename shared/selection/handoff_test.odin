#+build !freestanding
package selection

import "core:testing"

@(test)
conditional_transition :: proc(t: ^testing.T) {
	testing.expect(t,review(.Open,0) == {} && review(.Close,0) == {} && review(.None,1) == {})
	for intent in ([?]Intent{.Open,.Close,.New}) {
		serial := u64(0) if intent == .New else u64(14)
		h := review(intent,serial)
		confirm(&h,true)
		testing.expect(t,!pending(h,serial) && h.stage == .Review)
		saving(&h)
		testing.expect(t,!pending(h,serial))
		failed := h
		confirm(&failed,false)
		confirm(&failed,true)
		testing.expect(t,failed == {})
		confirm(&h,true)
		testing.expect(t,pending(h,serial) && !pending(h,serial+1) && h.intent == intent)
	}
}
