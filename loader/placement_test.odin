#+build linux
package loader

import "core:sys/linux"
import "core:testing"
import "os:abi"

// The mock firmware lends alternating pages of a private mapping. It
// records every loan and accepts returns only in reverse allocation order.
@(thread_local)
backing: struct {
	base, count, capacity: u64,
	invalid: bool,
}

lend_page :: proc "c" (kind, memory: u32, pages: u64, base: ^u64) -> u64 {
	if kind != 1 || memory != 2 || base^ != abi.BOOT_LIMIT-1 || pages == 0 { backing.invalid = true }
	if pages != 1 || backing.count >= backing.capacity { return 1 }
	base^ = backing.base+backing.count*2*abi.PAGE
	backing.count += 1
	return 0
}

take_back :: proc "c" (address, pages: u64) -> u64 {
	if backing.count == 0 { backing.invalid = true; return 1 }
	backing.count -= 1
	if pages != 1 || address != backing.base+backing.count*2*abi.PAGE { backing.invalid = true }
	return 0
}

@(test)
fragmented_backing_copies_zeroes_and_returns_each_run :: proc(t: ^testing.T) {
	size :: (abi.BOOT_RUNS+1)*2*abi.PAGE
	for start := uintptr(16<<20); start+size < abi.BOOT_LIMIT; start += 2<<20 {
		p, err := linux.mmap(start, size, {.READ,.WRITE}, {.PRIVATE,.ANONYMOUS,.FIXED_NOREPLACE})
		if err != .NONE { continue }
		defer linux.munmap(p,size)
		if uintptr(p) != start { continue }
		dest := cast(^[size]u8)p
		for &v in dest { v = 0xab }
		source: [abi.PAGE+7]u8
		for &v in source { v = 0x39 }
		bs := Boot_Services{allocate=lend_page,free=take_back}
		b: abi.Boot
		b.kernel.count = 1
		b.kernel.segments[0] = {abi.KERNEL_BASE,u64(uintptr(&source)),len(source),3*abi.PAGE,abi.R}
		backing = {base=u64(start),capacity=3}
		testing.expect(t,place_kernel(&bs,&b) && b.run_count == 3)
		for i in 0..<6*abi.PAGE {
			expected := u8(0xab)
			if (i/abi.PAGE)%2 == 0 { expected = 0x39 if (i/(2*abi.PAGE))*abi.PAGE+i%abi.PAGE < len(source) else 0 }
			if !testing.expect(t,dest[i] == expected) { break }
		}
		release_kernel(&bs,&b)
		testing.expect(t,backing.count == 0 && !backing.invalid && b.run_count == 0)
		for cap in ([2]u64{2,abi.BOOT_RUNS+1}) {
			backing.capacity = cap
			b.kernel.segments[0].memory_size = (abi.BOOT_RUNS+1)*abi.PAGE
			testing.expect(t,!place_kernel(&bs,&b) && b.run_count == min(cap,abi.BOOT_RUNS))
			release_kernel(&bs,&b)
			testing.expect(t,backing.count == 0 && !backing.invalid && b.run_count == 0)
		}
		return
	}
	testing.expect(t,false,"no free low address for mock firmware")
}
