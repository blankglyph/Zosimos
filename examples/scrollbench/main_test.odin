#+build !freestanding
package scrollbench

import "core:testing"

@(test)
deadlines_use_the_original_epoch :: proc(t: ^testing.T) {
	for rate in ([]int{50_000, 59_940, 59_970, 60_000, 120_000, 144_000}) {
		count := (600*rate+999)/1000
		testing.expect(t, count+WARM < 100_000)
		for slot in 0..<count {
			at := deadline(slot, rate)
			testing.expect(t, current_slot(at, rate) == slot)
			testing.expect(t, current_slot(deadline(slot+1, rate)-1, rate) == slot)
		}
		testing.expect(t, current_slot(600*NS_PER_SECOND-1, rate) == count-1)
	}
}

@(test)
skip_expired_slots_without_accumulating_drift :: proc(t: ^testing.T) {
	testing.expect(t, deadline(1, 60_000) == 16_666_666)
	testing.expect(t, current_slot(50_000_001, 60_000) == 3)
	testing.expect(t, deadline(35_982, 59_970) == 600*NS_PER_SECOND)
	testing.expect(t, current_slot(4*NS_PER_SECOND-1, 59_970) == 239)
	testing.expect(t, parse("59970") == 59_970 && parse("59.97") == 0)
}
