#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
firmware_map_rejects_partial_or_overlapping_evidence :: proc(t: ^testing.T) {
	m: abi.Physical_Map
	data := [3]Descriptor{
		{kind=7,physical=1<<32,pages=512},
		{kind=7,physical=0x100000,pages=100},
		{kind=0,physical=0x80000000,pages=1},
	}
	testing.expect(t, abi.classify(&m,&data[0],size_of(data),40,1,{}))
	testing.expect_value(t, m.count, 3)
	testing.expect_value(t, m.ranges[2].base, u64(1)<<32)
	testing.expect(t, abi.device_range(&m,0x90000000,abi.PAGE))
	for base in ([]u64{0x100000,0x80000000,(1<<32)-1,1<<32,max(u64)-2047}) {
		testing.expect(t, !abi.device_range(&m,base,abi.PAGE))
	}
	for desc in ([]Descriptor{{kind=7,physical=0x100000,pages=1}, {kind=7,physical=0x100001,pages=1},
	                         {kind=7,physical=0x1000000,pages=max(u64)}, {kind=7,physical=0x1000000}}) {
		data[0] = desc
		testing.expect(t, !abi.classify(&m,&data[0],size_of(data),40,1,{}))
		testing.expect_value(t, m.count, 0)
		testing.expect(t, !abi.device_range(&m,0x90000000,abi.PAGE))
	}
	testing.expect(t, !abi.classify(&m,&data[1],39,40,1,{}))
	testing.expect(t, !abi.classify(&m,&data[1],40,40,2,{}))
	testing.expect(t, !abi.classify(&m,&data[1],40,0,1,{}))
	testing.expect(t, !abi.classify(&m,&data[1],0,40,1,{}))
}

@(test)
occupied_kernel_destination_and_fragmented_backing :: proc(t: ^testing.T) {
	m: abi.Physical_Map
	data := [3]Descriptor{
		{kind=2,attributes=abi.CACHE_WB,physical=1<<20,pages=(31<<20)/abi.PAGE},
		{kind=0,physical=abi.KERNEL_BASE,pages=1},
		{kind=2,attributes=abi.CACHE_WB,physical=128<<20,pages=1},
	}
	testing.expect(t, abi.classify(&m,&data[0],size_of(data),40,1,{}))
	b := abi.Boot{magic=abi.MAGIC,version=abi.BOOT_VERSION,info=1<<20,raw=2<<20,raw_size=4096,
	              bundle=6<<20,bundle_size=4096,memory_map=10<<20,tables=11<<20,run_count=2,table_pages=abi.BOOT_TABLE_PAGES}
	b.kernel.entry, b.kernel.count = abi.KERNEL_BASE, 1
	b.kernel.segments[0] = {abi.KERNEL_BASE,b.raw,16,abi.PAGE+7,abi.R|abi.X}
	b.init.entry, b.init.count = abi.USER_BASE, 1
	b.init.segments[0] = {abi.USER_BASE,b.bundle+8,16,16,abi.R|abi.X}
	b.runs[0] = {abi.KERNEL_BASE,16<<20,abi.PAGE}
	b.runs[1] = {abi.KERNEL_BASE+abi.PAGE,128<<20,abi.PAGE}
	testing.expect(t, abi.check_placement(&m,&b))
	for pages in ([]u64{0,1,abi.SMALL_BOOT_TABLE_PAGES,abi.BOOT_TABLE_PAGES+1,max(u64)}) {
		probe := b
		probe.table_pages = pages
		testing.expect_value(t, abi.check_placement(&m,&probe), pages == abi.SMALL_BOOT_TABLE_PAGES)
	}
	for addr in ([]u64{0,abi.KERNEL_BASE,b.raw,b.bundle,b.info,b.memory_map,b.tables,16<<20,max(u64)}) {
		bad := b
		bad.runs[1].physical = addr
		testing.expect(t,!abi.check_placement(&m,&bad))
	}
	bad := b
	bad.version -= 1<<32
	testing.expect(t,!abi.check_placement(&m,&bad))
	bad = b
	bad.run_count = 1
	testing.expect(t,!abi.check_placement(&m,&bad))
	bad = b
	bad.runs[1].virtual -= abi.PAGE
	testing.expect(t,!abi.check_placement(&m,&bad))
	bad = b
	bad.kernel.segments[0].flags |= abi.W
	testing.expect(t,!abi.check_placement(&m,&bad))
	bad = b
	bad.init.segments[0].source = b.bundle+b.bundle_size-1
	testing.expect(t,!abi.check_placement(&m,&bad))
	b.display = {base=b.runs[0].physical+4,width=1,height=1,stride=1,bytes=4,format=abi.RGBX}
	m.display = b.display
	testing.expect(t,!abi.check_placement(&m,&b))
}

@(test)
driver_grants_require_full_reachable_pages :: proc(t: ^testing.T) {
	for id in ([]u32{0x10421af4,0x29228086,0x00101b36,abi.VIRTIO_INPUT,0x10501af4}) {
		limit := abi.dma_limit(id)
		info: abi.Device_Info
		info.config[0] = id
		for &p, i in info.dma { p = limit-u64(len(info.dma)-i)*abi.PAGE }
		testing.expect(t,abi.valid_dma_pages(&info))
		testing.expect(t,dma_candidate(info.dma[:],8,limit))
		testing.expect(t,!dma_candidate(info.dma[:],9,limit))
		testing.expect(t,!dma_candidate(info.dma[:],8,limit-1))
		for addr in ([]u64{0,1,info.dma[1],limit,1<<32,max(u64)-4095}) {
			info.dma[7] = addr
			testing.expect(t,!abi.valid_dma_pages(&info))
			testing.expect(t,!dma_candidate(info.dma[:],8,limit))
		}
	}
	testing.expect_value(t,abi.dma_limit(0),u64(0))
	info: abi.GPU_Info
	testing.expect(t,!gpu_ranges([]u64{abi.PAGE,1<<32},&info))
}

@(test)
platform_apertures_are_never_allocator_candidates :: proc(t: ^testing.T) {
	for p in ([]u64{0xb0000000,0xbffff000,0xfec00000,0xfee00000,0xfffff000,abi.DIRECT_SPAN}) {
		testing.expect(t,!ram_supported({p,p+abi.PAGE,7,false,abi.CACHE_WB},0xb0000000))
	}
	for p in ([]u64{0xaffff000,0xc0000000,1<<32,abi.DIRECT_SPAN-abi.PAGE}) {
		testing.expect(t,ram_supported({p,p+abi.PAGE,7,false,abi.CACHE_WB},0xb0000000))
	}
	testing.expect(t,!ram_supported({0xa0000000,0xc0000000,7,false,abi.CACHE_WB},0xb0000000))
	testing.expect(t,!ram_supported({1<<20,2<<20,7,false,abi.CACHE_WB},max(u64)))
}

@(test)
firmware_cache_capabilities_constrain_each_mapping :: proc(t: ^testing.T) {
	m: abi.Physical_Map
	d := Descriptor{kind=7,physical=0x80000000,pages=1}
	for a in ([5]u64{0,abi.CACHE_UC,abi.CACHE_WB,15,1<<63|15}) {
		d.attributes = a
		d.kind = 7
		testing.expect(t,abi.classify(&m,&d,size_of(d),size_of(d),1,{}))
		testing.expect(t,abi.ordinary_ram(m.ranges[0]) == (a == abi.CACHE_WB || a == 15))
		testing.expect(t,!abi.mmio_compatible(&m,d.physical,abi.PAGE))
		d.kind = 11
		testing.expect(t,abi.classify(&m,&d,size_of(d),size_of(d),1,{}))
		testing.expect(t,!abi.ordinary_ram(m.ranges[0]))
		testing.expect(t,abi.device_range(&m,d.physical,abi.PAGE) == (a == abi.CACHE_UC || a == 15))
	}
}
