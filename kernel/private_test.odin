#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
private_launch_cost_and_overlap :: proc(t: ^testing.T) {
	pd: Table
	standard := abi.STACK_PAGES+2
	expected := [5]int{0, 1, 1, 2, 2}
	for pages, i in ([5]int{0, 1, 512, 513, 1024}) {
		tables := expected[i]
		cost := standard+pages+tables
		testing.expect_value(t, check_private(&pd, u64(pages), cost), 0)
		testing.expect_value(t, check_private(&pd, u64(pages), cost-1), abi.NO_SPACE)
	}
	testing.expect_value(t, check_private(&pd, abi.PRIVATE_MAX_PAGES+1, max(int)), abi.INVALID)
	testing.expect_value(t, check_private(&pd, max(u64), max(int)), abi.INVALID)
	pd[PRIVATE_PD+1] = BRANCH
	testing.expect_value(t, check_private(&pd, 512, 1024), 0)
	testing.expect_value(t, check_private(&pd, 513, 1024), abi.BUSY)
	testing.expect(t, pd[PRIVATE_PD] == 0 && pd[PRIVATE_PD+1] == BRANCH)
	pd[PRIVATE_PD] = BRANCH
	testing.expect_value(t, check_private(&pd, 1, 1024), abi.BUSY)
}
