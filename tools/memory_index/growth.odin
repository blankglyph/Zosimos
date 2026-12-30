package memory_index

import "base:intrinsics"
import "os:abi"
import rt "os:native"

// Exercise the raw private operations independently of the allocator test.
INDEX_PAGES :: (FULL*8+abi.PAGE-1)/abi.PAGE
BLOCK :: 512

change :: proc "contextless" (r: ^abi.Region_Result, op: u64, first, count: int, want := 0) {
	answer, rc := rt.private_memory({op=op,id=r.id,revision=r.revision,
	                                offset=u64(first)*abi.PAGE,bytes=u64(count)*abi.PAGE})
	if rc != want { rt.exit(20+int(op)) }
	if rc == 0 { r^ = answer }
}

index_growth :: proc "contextless" (mode: string) -> ! {
	r,rc := rt.private_memory({op=abi.REGION_RESERVE,bytes=64<<20,alignment=2<<20})
	if rc != 0 || r.base%(2<<20) != 0 || r.bytes != 64<<20 { rt.exit(10) }
	p := cast([^]u64)uintptr(r.base)
	change(&r,abi.REGION_COMMIT,0,1024)
	for i in 0..<524288 { intrinsics.volatile_store(&p[i],reference(i)) }
	change(&r,abi.REGION_COMMIT,1024,INDEX_PAGES-1024)
	for i in 524288..<FULL { intrinsics.volatile_store(&p[i],reference(i)) }
	for i in 0..<FULL {
		if intrinsics.volatile_load(&p[i]) != reference(i) { rt.exit(11) }
	}
	change(&r,abi.REGION_QUERY,0,INDEX_PAGES)
	if r.committed != INDEX_PAGES || r.readable != INDEX_PAGES || r.writable != INDEX_PAGES ||
	   r.data != INDEX_PAGES || r.records != 1 || r.directories != 1 || r.leaves != 3 { rt.exit(12) }

	if mode == "churn" {
		emit("Growing and returning.\r\n")
		for {
			change(&r,abi.REGION_COMMIT,INDEX_PAGES,16350-INDEX_PAGES)
			change(&r,abi.REGION_DECOMMIT,INDEX_PAGES,16350-INDEX_PAGES)
		}
	}

	// Fill this application's allowance exactly, including the book and tables.
	// 16,350 data + 32 leaves + one directory + one book.
	change(&r,abi.REGION_COMMIT,INDEX_PAGES,16350-INDEX_PAGES)
	change(&r,abi.REGION_COMMIT,16350,1,abi.REGION_LIMIT)
	stale := r
	change(&r,abi.REGION_DECOMMIT,7,1)
	if r.changed != 1 || p[3583] != reference(3583) || p[4096] != reference(4096) { rt.exit(13) }
	change(&r,abi.REGION_COMMIT,6,2,abi.REGION_OVERLAP)
	change(&r,abi.REGION_COMMIT,16350,1)
	change(&r,abi.REGION_COMMIT,7,1,abi.REGION_LIMIT)
	change(&r,abi.REGION_DECOMMIT,INDEX_PAGES,16351-INDEX_PAGES)
	change(&r,abi.REGION_COMMIT,7,1)
	change(&stale,abi.REGION_DECOMMIT,7,1,abi.REGION_STALE)
	for i in 3584..<4096 {
		if intrinsics.volatile_load(&p[i]) != 0 { rt.exit(14) }
		intrinsics.volatile_store(&p[i], reference(i))
	}
	// Scatter returns in a leaf, then include the old holes in the full trim.
	for i in 0..<64 { change(&r,abi.REGION_DECOMMIT,BLOCK+2*i,1) }
	change(&r,abi.REGION_DECOMMIT,BLOCK,BLOCK)
	if r.changed != BLOCK-64 || r.data != INDEX_PAGES-BLOCK || r.leaves != 2 { rt.exit(15) }
	rev := r.revision
	change(&r,abi.REGION_DECOMMIT,BLOCK,BLOCK)
	if r.changed != 0 || r.revision != rev { rt.exit(16) }
	for i in 0..<FULL {
		if i >= 262144 && i < 524288 { continue }
		if intrinsics.volatile_load(&p[i]) != reference(i) { rt.exit(17) }
	}
	emit("600000 offsets. Middle returned.\r\n")
	if mode == "hole" {
		rt.wait_any([]int{abi.SELF})
		rt.exit(18)
	}
	if mode == "crash" {
		_ = intrinsics.volatile_load(&p[262144])
		rt.exit(19)
	}
	if mode == "leave" { rt.exit(0) }
	change(&r,abi.REGION_DECOMMIT,0,int(r.bytes/abi.PAGE))
	if r.data+r.directories+r.leaves != 0 || r.records != 1 { rt.exit(26) }
	if mode == "empty" {
		emit("Empty reservation retained.\r\n")
		rt.exit(0)
	}
	change(&r,abi.REGION_COMMIT,0,INDEX_PAGES)
	for i in 0..<FULL {
		if intrinsics.volatile_load(&p[i]) != 0 { rt.exit(27) }
		intrinsics.volatile_store(&p[i],reference(i))
	}
	change(&r,abi.REGION_RELEASE,0,0)
	if r.records+r.data+r.directories+r.leaves != 0 { rt.exit(28) }
	change(&r,abi.REGION_COMMIT,0,1,abi.REGION_STALE)
	emit("Regrown zeroed. Released.\r\n")
	rt.exit(0)
}

// A second small build fits the foreground launch ticket. On a small guest
// the physical limit arrives before the per-application limit.
pressure_index :: proc "contextless" () -> ! {
	r,rc := rt.private_memory({op=abi.REGION_RESERVE,bytes=64<<20,alignment=2<<20})
	if rc != 0 { rt.exit(30) }
	p := cast([^]u64)uintptr(r.base)
	change(&r,abi.REGION_COMMIT,0,INDEX_PAGES)
	for i in 0..<FULL { intrinsics.volatile_store(&p[i], reference(i)) }
	// Leave one isolated hole to consume a last frame without a new table.
	change(&r,abi.REGION_DECOMMIT,11,1)
	end := INDEX_PAGES
	for n := 4096; n > 0; n /= 2 {
		for {
			answer, status := rt.private_memory({op=abi.REGION_COMMIT,id=r.id,revision=r.revision,
			                                    offset=u64(end)*abi.PAGE,bytes=u64(n)*abi.PAGE})
			if status == abi.REGION_BACKING { break }
			if status != 0 { rt.exit(31) }
			r = answer
			end += n
		}
	}
	reply, status := rt.private_memory({op=abi.REGION_COMMIT,id=r.id,revision=r.revision,
	                                   offset=11*abi.PAGE,bytes=abi.PAGE})
	if status == 0 { r = reply } else if status != abi.REGION_BACKING { rt.exit(32) }
	change(&r,abi.REGION_COMMIT,end,1,abi.REGION_BACKING)
	change(&r,abi.REGION_DECOMMIT,7,1)
	if r.changed != 1 { rt.exit(33) }
	change(&r,abi.REGION_COMMIT,7,1)
	if intrinsics.volatile_load(&p[3584]) != 0 || p[3583] != reference(3583) || p[4096] != reference(4096) { rt.exit(34) }
	change(&r,abi.REGION_DECOMMIT,7,1)
	change(&r,abi.REGION_DECOMMIT,BLOCK,BLOCK)
	change(&r,abi.REGION_COMMIT,7,1)
	change(&r,abi.REGION_COMMIT,BLOCK,BLOCK)
	if intrinsics.volatile_load(&p[262144]) != 0 || p[262143] != reference(262143) || p[524288] != reference(524288) { rt.exit(35) }
	emit("Backing refused. Retry passed.\r\n")
	rt.wait_any([]int{abi.SELF})
	rt.exit(36)
}
