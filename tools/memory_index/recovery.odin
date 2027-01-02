// Installed, output-only pressure exercises. All loads are real application
// allocations under the normal account. Never change the guest free count.
package memory_index

import "base:intrinsics"
import "base:runtime"
import "os:abi"
import rt "os:native"

// Both layouts reserve the same extents and own the same number of data
// pages. Only the distribution of those pages across tables changes.
stop_layout :: proc(sparse: bool) {
	for i in 0..<16 {
		r,rc := rt.private_memory({op=abi.REGION_RESERVE, bytes=1<<30, alignment=1<<30})
		check(rc==0,83)
		if sparse {
			for j in 0..<min(512,8000-i*512) {
				change(&r,abi.REGION_COMMIT,j*512,1)
			}
		} else if i==0 {
			change(&r,abi.REGION_COMMIT,0,8000)
		}
		if i==0 {
			p := cast(^u8)uintptr(r.base)
			check(intrinsics.volatile_load(p)==0,81)
			intrinsics.volatile_store(p,99)
		}
	}
	emit("Ready to stop.\r\n")
	rt.wait_any([]int{abi.SELF})
}

// Under the normal policy a 512 KiB block can leave the next allocation
// in a fresh leaf. With one remaining frame only the compact fit works.
last_frame :: proc() {
	a := rt.app_allocator(true)
	x,err := make([]byte,512*1024,a)
	check(err==nil,84)
	x[0]=45
	load := exhaust()
	change(&load,abi.REGION_DECOMMIT,10,1)
	check(load.data+load.directories+load.leaves+load.records==16_383,85)
	b,ec := make([]byte,abi.PAGE)
	check(ec==nil && rt.heap_stats().retries==1,86)
	b[0]=77
	change(&load,abi.REGION_RELEASE,0,0)
	// Spending headroom can block stable growth even after the pressure
	// goes away. Removing the neighbor makes the same resize possible.
	size := len(x)+abi.PAGE
	_,why := runtime.mem_resize(raw_data(x),len(x),size,1,a)
	check(why==.Out_Of_Memory && rt.allocation_failure().cause==.Stable_Address,87)
	check(x[0]==45 && b[0]==77 && delete(b)==nil,88)
	next,e := runtime.mem_resize(raw_data(x),len(x),size,1,a)
	check(e==nil && raw_data(next)==raw_data(x) && next[0]==45,89)
	check(delete(next,a)==nil && rt.heap_stats().regions==0,90)
	emit("Last page fit. Stable retry passed.\r\n")
}

// On the small guest physical memory runs out before the account limit.
// Leave one interior hole. A last frame can be consumed in an existing
// table even if the next contiguous page would require a new table.
physical_pressure :: proc(mode: string) {
	index: [dynamic]u64
	check(resize(&index,INITIAL)==nil,91)
	generate(index[:],0)
	check(resize(&index,FULL)==nil,92)
	generate(index[:],INITIAL)
	verify(index[:])
	old := raw_data(index)
	r,rc := rt.private_memory({op=abi.REGION_RESERVE,bytes=64*MIB,alignment=2*MIB})
	check(rc==0,93)
	change(&r,abi.REGION_COMMIT,0,16)
	p := cast([^]u64)uintptr(r.base)
	for i in 0..<16 {
		check(intrinsics.volatile_load(&p[i*512])==0,94)
		intrinsics.volatile_store(&p[i*512],u64(200+i))
	}
	change(&r,abi.REGION_DECOMMIT,7,2)
	end := 16
	for n:=1024; n>0; n/=2 {
		for {
			answer,status := rt.private_memory({op=abi.REGION_COMMIT,id=r.id,revision=r.revision,
			                                  offset=u64(end)*abi.PAGE,bytes=u64(n)*abi.PAGE})
			if status==abi.REGION_BACKING { break }
			check(status==0,95)
			r=answer
			end+=n
		}
	}
	reply,status:=rt.private_memory({op=abi.REGION_COMMIT,id=r.id,revision=r.revision,
	                                  offset=8*abi.PAGE,bytes=abi.PAGE})
	if status==0 { r=reply } else { check(status==abi.REGION_BACKING,96) }
	check(reserve(&index,FULL+1024)==.Out_Of_Memory && rt.allocation_failure().cause==.Backing,97)
	check(raw_data(index)==old && cap(index)==FULL && len(index)==FULL,98)
	verify(index[:])
	check(intrinsics.volatile_load(&p[6*512])==206 && intrinsics.volatile_load(&p[9*512])==209,99)
	emit("No backing. Index intact.\r\n")
	switch mode {
	case "hold": rt.wait_any([]int{abi.SELF})
	case "leave": return
	case "crash":
		// The same inaccessible-hole control as the raw region exercise.
		_ = intrinsics.volatile_load(&p[7*512])
		rt.exit(19)
	case "recover":
		change(&r,abi.REGION_RELEASE,0,0)
		check(reserve(&index,FULL+1024)==nil,18)
		verify(index[:])
		check(delete(index)==nil && rt.heap_stats().regions==0,19)
		emit("Returned and retried.\r\n")
	}
}

// This control must use ordinary launch frames even when a terminal's
// command ticket is free. Keep a page of offsets across the peer allocation.
peer_offsets: [abi.PAGE/size_of(u64)]u64

run_recovery :: proc() {
	storage: rt.Args
	args := rt.args(&storage)
	if len(args)!=1 { rt.exit(1) }
	mode := args[0]
	switch mode {
	case "dense","sparse": stop_layout(mode=="sparse")
	case "compact": last_frame()
	case "hold","leave","crash","recover": physical_pressure(mode)
	case "peer":
		generate(peer_offsets[:],0)
		b,e:=make([]byte,abi.PAGE)
		check(e==nil && b[0]==0,20)
		b[0]=77
		verify(peer_offsets[:])
		emit("Peer active.\r\n")
		rt.wait_any([]int{abi.SELF})
	case: rt.exit(1)
	}
}
