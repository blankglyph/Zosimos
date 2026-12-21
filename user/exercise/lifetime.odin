package exercise

import "os:abi"
import rt "os:native"

// A retained endpoint names the delegation branch. Both workers use the
// same method, including the same launch path through init's temporary copy.
exercise_lifetime :: proc "contextless" (launcher: int) {
	root := rt.mint_endpoint(CALLBACK)
	left, right := rt.duplicate(root), rt.duplicate(root)
	if root < 0 || left < 0 || right < 0 { rt.exit(1) }
	a := launch_worker(launcher, left, "revoke")
	if a < 0 || rt.wait_any([]int{abi.SELF}, 2000) <= 0 { rt.exit(1) }
	b := launch_worker(launcher, right, "survive")
	if b < 0 || rt.revoke_descendants(left) != 0 { rt.exit(1) }
	branches := []int{left, right, root}
	released := rt.wait_any(nil, 0, branches)
	if !rt.ready(released, left) || rt.ready(released, right) || rt.ready(released, root) { rt.exit(1) }
	// The sibling's pending call must survive. Release and request readiness
	// can be observed together, without consuming either.
	events := rt.wait_any([]int{abi.SELF}, 2000, []int{right})
	if !rt.ready(events, abi.SELF) || rt.ready(events, right) { rt.exit(1) }
	request := rt.receive()
	if request.op != CALLBACK || string(request.bytes[:request.length]) != "sibling" { rt.exit(1) }
	rt.reply(42)
	if !rt.ready(rt.wait_any(nil, 2000, []int{right}), right) || !exited(a) || !exited(b) { rt.exit(1) }

	// The revoked branch can be delegated again. A fault must also release it.
	failing := rt.launch_on(launcher, []rt.Grant{{"resource", left}}, "fault")
	if failing < 0 || !rt.ready(rt.wait_any(nil, 2000, []int{left}), left) ||
	   !page_faulted(failing, abi.KERNEL_BASE) { rt.exit(1) }
	if rt.close(left) != 0 || rt.close(right) != 0 ||
	   !rt.ready(rt.wait_any(nil, 0, []int{root}), root) { rt.exit(1) }

	// Reuse the same slots. No stale token may access the replacement,
	// including through an offer, a release watch or a wait on a new child.
	replacement := rt.duplicate(root)
	if replacement < 0 || replacement == left || abi.slot_of(u64(replacement)) != abi.slot_of(u64(left)) ||
	   rt.revoke_descendants(left) != abi.DENIED || rt.duplicate(left) != abi.DENIED ||
	   launch_worker(launcher, left, "revoke") != abi.DENIED ||
	   rt.wait_any(nil, 0, []int{left}) != abi.DENIED || rt.close(left) != abi.DENIED ||
	   rt.close(replacement) != 0 || rt.close(root) != 0 { rt.exit(1) }
	old := rt.launch("fault")
	if !page_faulted(old, abi.KERNEL_BASE) { rt.exit(1) }
	fresh := rt.launch("fault")
	if fresh < 0 || old == fresh || abi.slot_of(u64(old)) != abi.slot_of(u64(fresh)) ||
	   !wait_denied(old) || rt.close(old) != abi.DENIED || rt.wait_any([]int{old}, 0) != abi.DENIED ||
	   !page_faulted(fresh, abi.KERNEL_BASE) { rt.exit(1) }
	rt.write("branch revocation and lifetime passed\r\n")
}
