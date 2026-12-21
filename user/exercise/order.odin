package exercise

import "os:abi"
import rt "os:native"

ORDER_CALL :: 501
ORDER_GATE :: 502

order_worker :: proc "contextless" (name: string) -> ! {
	if name != "Q" {
		gate := rt.handle("gate")
		if !rt.ready(rt.wait_any([]int{gate}, 3000), gate) { rt.exit(1) }
	}
	server := rt.handle("peer")
	for _ in 0..<(1 if name == "Q" else 8) {
		if rt.request(server, ORDER_CALL, name) != 0 { rt.exit(1) }
	}
	rt.exit(0)
}

// Allocate the two busy clients first, but hold them until Q is queued.
// Only Q's position is fixed. Subsequent arrivals depend on scheduling.
exercise_order :: proc "contextless" (launcher: int) {
	server, gate := rt.mint_endpoint(ORDER_CALL), rt.mint_endpoint(ORDER_GATE)
	grants := []rt.Grant{{"peer", server}, {"gate", gate}}
	children: [3]int
	for name, i in ([3]string{"A", "B", "Q"}) {
		children[i] = rt.launch_on(launcher, grants[:1 if name == "Q" else 2], "worker", name)
		if children[i] < 0 { rt.exit(1) }
	}
	if !rt.ready(rt.wait_any([]int{abi.SELF}, 3000), abi.SELF) ||
	   rt.set_ready(ORDER_GATE, true) != 0 { rt.exit(1) }
	for i in 0..<17 {
		for _ in 0..<2 { rt.invoke(abi.SYS_SLEEP_TICK) }
		for _ in 0..<5 {
			if !rt.ready(rt.wait_any([]int{abi.SELF}, 1000), abi.SELF) { rt.exit(1) }
		}
		m, offers := rt.receive_offers(poll=true)
		if m == nil || offers != 0 || m.op != ORDER_CALL || m.length != 1 ||
		   (m.bytes[0] == 'Q') != (i == 0) { rt.exit(1) }
		m^ = {}
		rt.reply(0)
	}
	for child in children { if !exited(child) { rt.exit(1) } }
	if rt.set_ready(ORDER_GATE, false) != 0 || rt.close(gate) != 0 || rt.close(server) != 0 { rt.exit(1) }
	rt.write("oldest pending call passed\r\n")
}
