#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
independent_roles_keep_their_capacity :: proc(t: ^testing.T) {
	peers: [3]Task
	entries := [3]Reservation{{}, {key=7, limit=30, held=30}, {key=8, limit=40, held=40}}
	testing.expect_value(t, admit(peers[:], entries[:], 0, 0, abi.SPACE_TABLES-1), abi.NO_SPACE)
	testing.expect_value(t, admit(peers[:], entries[:], 0, 0, abi.SPACE_TABLES), 0)
	testing.expect_value(t, admit(peers[:], entries[:], 9, 30, 29), abi.NO_SPACE)
	testing.expect_value(t, admit(peers[:], entries[:], 7, 31, 50), abi.INVALID)
	testing.expect_value(t, admit(peers[:], entries[:], 0, 30, 50), abi.INVALID)
	testing.expect_value(t, admit(peers[:], entries[:], 9, abi.LAUNCH_FRAMES-1, 50), abi.INVALID)
	for state in ([]State{.Building, .Ready, .Exited}) {
		peers[1].state = state
		testing.expect_value(t, admit(peers[:], entries[:], 7, 30, 50), abi.BUSY)
	}
	peers[0].state, peers[1].state = .Exited, .Free
	testing.expect_value(t, admit(peers[:], entries[:], 0, 0, 100), abi.NO_SPACE)
	testing.expect_value(t, admit(peers[:], entries[:], 7, 30, 0), 1)
	testing.expect_value(t, admit(peers[:], entries[:], 8, 40, 0), 2)
	testing.expect_value(t, retire_reservation({}, 7), abi.DENIED)
}
