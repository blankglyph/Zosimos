#+build !freestanding
package block

import "core:testing"
import "os:store"

@(test)
only_a_matching_virtio_completion_releases_the_buffer :: proc(t: ^testing.T) {
	testing.expect(t, virtio_result(0, 0) == .Success)
	testing.expect(t, virtio_result(0, 1) == .Device_Error && virtio_result(0, 2) == .Device_Error)
	testing.expect(t, virtio_result(1, 0) == .Unresolved && virtio_result(1, 1) == .Unresolved)
	testing.expect(t, virtio_result(0, 255) == .Unresolved && virtio_result(0, 3) == .Unresolved)
}

// Private to the scripted transfer test. A second issue while the
// previous attempt is live would overwrite the device's data page.
script: struct {
	results: [2]Virtio_Result,
	calls, starts, failed_start: int,
	pending, overlap: bool,
}

test_issue :: proc "contextless" (_: Command) -> Virtio_Result {
	if script.pending { script.overlap = true }
	result := script.results[script.calls]
	script.calls += 1
	script.pending = result == .Unresolved
	return result
}

test_start :: proc "contextless" (recovering: bool) -> u64 {
	script.starts += 1
	if !recovering || script.starts == script.failed_start { return 0 }
	script.pending = false
	return 1024
}

@(test)
every_unresolved_attempt_requires_retirement :: proc(t: ^testing.T) {
	for c in ([]struct {
		op: store.Operation,
		results: [2]Virtio_Result,
		spent, fail: int,
		want: Virtio_Result,
		calls, resets: int,
	}{
		{.Read,  {.Unresolved, .Success},      0, 0, .Success,      2, 1},
		{.Read,  {.Unresolved, .Unresolved},   0, 0, .Device_Error, 2, 2},
		{.Read,  {.Unresolved, .Unresolved},   0, 2, .Unresolved,   2, 2},
		{.Read,  {.Unresolved, .Unresolved},   1, 0, .Unresolved,   2, 1},
		{.Read,  {.Device_Error, .Unresolved}, 0, 0, .Device_Error, 2, 1},
		{.Read,  {.Device_Error, .Unresolved}, 0, 1, .Unresolved,   2, 1},
		{.Read,  {.Device_Error, .Device_Error}, 2, 0, .Device_Error, 2, 0},
		{.Read,  {.Device_Error, .Success},    2, 0, .Success,      2, 0},
		{.Write, {.Unresolved, .Success},      0, 0, .Device_Error, 1, 1},
		{.Write, {.Device_Error, .Success},    0, 0, .Device_Error, 1, 0},
		{.Flush, {.Device_Error, .Success},    2, 0, .Device_Error, 1, 0},
		{.Flush, {.Unresolved, .Success},      2, 0, .Unresolved,   1, 0},
	}) {
		script = {results=c.results, failed_start=c.fail}
		resets := c.spent
		got := virtio_transfer({op=c.op}, 1024, &resets, test_issue, test_start)
		testing.expect_value(t, got, c.want)
		testing.expect(t, !script.overlap && script.pending == (got == .Unresolved))
		testing.expect(t, script.calls == c.calls && script.starts == c.resets && resets == c.spent+c.resets)
	}
}
