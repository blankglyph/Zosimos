#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
gpu_backing_coalesces_in_mapping_order :: proc(t: ^testing.T) {
	info: abi.GPU_Info
	testing.expect(t, !gpu_ranges(nil, &info))
	testing.expect(t, gpu_ranges([]u32{4096,8192,16384,20480,12288}, &info))
	testing.expect(t, info.count == 3 && info.ranges[0] == {4096,8192,0} &&
	               info.ranges[1] == {16384,8192,0} && info.ranges[2] == {12288,4096,0})
	fragmented: [len(info.ranges)+1]u32
	for &frame, i in fragmented { frame = u32((i+1)*abi.PAGE*2) }
	testing.expect(t, gpu_ranges(fragmented[:len(info.ranges)], &info))
	testing.expect(t, !gpu_ranges(fragmented[:], &info))
}
