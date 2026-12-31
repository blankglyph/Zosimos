// Installed SDK checks. This application receives only the ordinary output
// grant. Extra direct reservations provide competing demand, never index data.
package memory_index

import "base:runtime"
import "os:abi"
import "os:heap"
import rt "os:native"

check :: proc(ok: bool, code: int) {
	if !ok {
		s :: "Heap check 00 failed.\r\n"
		message: [len(s)]u8
		copy(message[:],transmute([]u8)string(s))
		message[11] = '0'+u8(code/10)
		message[12] = '0'+u8(code%10)
		emit(string(message[:]))
		rt.exit(code)
	}
}

MIB :: 1 << 20
INITIAL :: 524_288

// Fill by accumulating generated line lengths. Check via the independent
// closed form used by the streaming control.
generate :: proc(entries: []u64, first: int) {
	offset := reference(first)
	for i in first..<len(entries) {
		entries[i] = offset
		offset += u64(2+i%31)
	}
}

verify :: proc(entries: []u64) {
	for v,i in entries { check(v==reference(i),11) }
}

exhaust :: proc() -> abi.Region_Result {
	r,rc := rt.private_memory({op=abi.REGION_RESERVE,bytes=64*MIB,alignment=2*MIB})
	check(rc==0,12)
	end := 0
	for n := 8192; n>0; n/=2 {
		for end+n<=16_384 {
			answer,status := rt.private_memory({op=abi.REGION_COMMIT,id=r.id,revision=r.revision,
				offset=u64(end)*abi.PAGE,bytes=u64(n)*abi.PAGE})
			if status == abi.REGION_LIMIT { break }
			check(status==0,13)
			r=answer
			end+=n
		}
	}
	check(r.data+r.directories+r.leaves+r.records==16_384,14)
	return r
}

exercise_index :: proc() {
	index: [dynamic]u64
	check(resize(&index,INITIAL)==nil,15)
	generate(index[:],0)
	first := raw_data(index)
	check(reserve(&index,FULL)==nil && cap(index)==FULL && raw_data(index)==first,16)
	check(rt.heap_stats().last_request==4_800_000 && rt.heap_stats().data_pages==1172,17)
	check(resize(&index,FULL)==nil,18)
	generate(index[:],INITIAL)
	verify(index[:])

	load := exhaust()
	check(reserve(&index,FULL+1024)==.Out_Of_Memory,19)
	failure := rt.allocation_failure()
	check(failure.cause==.Limit && failure.status==abi.REGION_LIMIT,20)
	check(raw_data(index)==first && cap(index)==FULL && len(index)==FULL,21)
	verify(index[:])
	emit(heap.advice(failure.cause))
	emit("\r\n")

	// Release a whole-page suffix at exhaustion. Retain part of a live page.
	check(resize(&index,INITIAL+1)==nil,22)
	ok,err := shrink(&index)
	check(ok && err==nil && raw_data(index)==first && rt.heap_stats().data_pages==1025,23)
	check(rt.allocation_failure().sequence==failure.sequence,24)
	change(&load,abi.REGION_QUERY,0,1)
	check(load.data+load.directories+load.leaves+load.records==16_384-147,25)
	check(resize(&index,FULL)==nil && raw_data(index)==first,26)
	for v in index[INITIAL+1:] { check(v==0,27) }
	generate(index[:],INITIAL+1)
	verify(index[:])
	change(&load,abi.REGION_RELEASE,0,0)
	check(reserve(&index,FULL+1024)==nil,28)
	verify(index[:])
	check(delete(index)==nil,29)
	emit("600000 offsets intact. Retry passed.\r\n")

	for batch in ([2]bool{false,true}) {
		a: [dynamic]u64
		check(resize(&a,INITIAL)==nil,30)
		generate(a[:],0)
		p := raw_data(a)
		if batch {
			n,e := append(&a,reference(INITIAL),reference(INITIAL+1))
			check(n==2 && e==nil && rt.heap_stats().last_request==8*MIB+64,31)
		} else {
			n,e := append(&a,reference(INITIAL))
			check(n==1 && e==nil && rt.heap_stats().last_request==8*MIB,32)
		}
		check(p==raw_data(a) && resize(&a,FULL)==nil,33)
		generate(a[:],INITIAL+(2 if batch else 1))
		verify(a[:])
		check(delete(a)==nil,34)
	}
}

exercise_move :: proc(stable, zero: bool) {
	a := rt.app_allocator(stable)
	data,err := runtime.mem_alloc(2*MIB,abi.PAGE,a)
	check(err==nil,35)
	for &v,i in data { v = u8(i+1) }
	neighbor,ne := make([]u8,MIB)
	check(ne==nil,36)
	neighbor[0]=41
	// Both modes must implement resize. Unsupported-mode fallback would
	// silently move a stable allocation even after an explicit refusal.
	old := raw_data(data)
	resize_block :: proc(old: rawptr, a: runtime.Allocator, zero: bool) -> ([]byte,runtime.Allocator_Error) {
		if zero { return runtime.mem_resize(old,2*MIB,9*MIB,abi.PAGE,a) }
		return runtime.non_zero_mem_resize(old,2*MIB,9*MIB,abi.PAGE,a)
	}
	if !stable {
		load := exhaust()
		replacement,why := resize_block(old,a,zero)
		check(why==.Out_Of_Memory && replacement==nil && rt.allocation_failure().cause==.Limit,37)
		for v,i in data { check(v==u8(i+1),38) }
		change(&load,abi.REGION_RELEASE,0,0)
	}
	result,why := resize_block(old,a,zero)
	if stable {
		check(why==.Out_Of_Memory && result==nil && rt.allocation_failure().cause==.Stable_Address,39)
	} else {
		check(why==nil && len(result)==9*MIB && raw_data(result)!=old,40)
		data = result
		if zero { for v in data[2*MIB:] { check(v==0,41) } }
	}
	for v,i in data[:2*MIB] { check(v==u8(i+1),42) }
	check(neighbor[0]==41 && delete(neighbor)==nil && delete(data,a)==nil,43)
}

exercise_context :: proc() {
	a := context.allocator
	other := rt.app_allocator(true)
	x,err := make([]u8,51,a)
	check(err==nil && delete(x,other)==.Invalid_Pointer,44)
	check(rt.allocation_failure().cause==.Wrong_Owner,45)
	x[0]=9
	y: [dynamic]u64
	check(resize(&y,16)==nil,46)
	{
		context.allocator = runtime.nil_allocator()
		check(reserve(&y,32)==nil && x[0]==9,47)
		check(delete(x,a)==nil && delete(y)==nil,48)
		_,tmp := make([]byte,7,context.temp_allocator)
		check(tmp==.Out_Of_Memory,49)
	}

	anchor,e := make([]byte,abi.PAGE)
	check(e==nil,50)
	idle,ei := make([]byte,64)
	check(ei==nil && delete(idle)==nil && rt.heap_stats().idle_pages==1,51)
	before := rt.heap_stats().retries
	load := exhaust()
	next,en := make([]byte,abi.PAGE)
	check(en==nil && rt.heap_stats().retries==before+1 && rt.heap_stats().idle_pages==0,52)
	_,again := make([]byte,abi.PAGE)
	check(again==.Out_Of_Memory && rt.heap_stats().retries==before+1,53)
	check(delete(next)==nil && delete(anchor)==nil,54)
	change(&load,abi.REGION_RELEASE,0,0)
}

exercise_expansion :: proc() {
	// Constrain the preferred span in the same allocator. Keep every
	// second page live. No gap can fit the new two-page allocation.
	h: heap.Heap
	heap.init(&h,rt.private_memory,16*abi.PAGE)
	a := heap.allocator(&h)
	pages: [15][]byte
	for &b,i in pages {
		err: runtime.Allocator_Error
		b,err=make([]byte,abi.PAGE,a)
		check(err==nil,55)
		b[0]=u8(i+10)
	}
	for b,i in pages { if i%2==0 { check(delete(b,a)==nil,56) } }
	check(h.stats.regions==1,57)
	buf,e:=make([]byte,2*abi.PAGE,a)
	check(e==nil && h.stats.regions==2,58)
	for b,i in pages {
		if i%2==1 { check(b[0]==u8(i+10) && delete(b,a)==nil,59) }
	}
	check(h.stats.regions==1 && delete(buf,a)==nil && h.stats.regions==0,60)

	// Force record refusal using independent, uncommitted reservations.
	holds: [48]abi.Region_Result
	for &r in holds {
		status: int
		r,status=rt.private_memory({op=abi.REGION_RESERVE,bytes=abi.PAGE,alignment=abi.PAGE})
		check(status==0,61)
	}
	_,err:=make([]byte,1)
	check(err==.Out_Of_Memory && rt.allocation_failure().cause==.Records,62)
	for &r in holds { change(&r,abi.REGION_RELEASE,0,0) }
	check(rt.allocation_failure().cause==.Records,63)
}

exercise_publication :: proc() {
	draft: [dynamic]u64
	check(resize(&draft,510)==nil && reserve(&draft,512)==nil,64)
	generate(draft[:],0)
	load:=exhaust()
	n,err:=append(&draft,reference(510),reference(511),reference(512),reference(513))
	check(n==2 && err==.Out_Of_Memory && len(draft)==512,65)
	verify(draft[:])
	seq_before:=rt.allocation_failure().sequence
	unchecked: map[int]int
	unchecked[1]=2
	check(len(unchecked)==0 && rt.allocation_failure().sequence>seq_before,79)
	index: map[int]int
	ptr,why:=map_insert(&index,1,2)
	check(why==.Out_Of_Memory && ptr==nil && len(index)==0,66)
	change(&load,abi.REGION_RELEASE,0,0)
	ptr,why=map_insert(&index,1,2)
	check(why==nil && ptr!=nil && ptr^==2 && delete(index)==nil,67)
	n,err=append(&draft,reference(512),reference(513))
	check(n==2 && err==nil && len(draft)==514,68)
	verify(draft[:])
	check(delete(draft)==nil,69)
	seq:=rt.allocation_failure().sequence
	fixed: [dynamic; 2]u64
	check(append(&fixed,1,2,3)==2 && rt.allocation_failure().sequence==seq,70)
}

blocks :: proc(mode: string) {
	b: [3][]u8
	for &v,i in b {
		e: runtime.Allocator_Error
		v,e=make([]u8,MIB)
		check(e==nil,71)
		for &x in v { x=u8(i+1) }
	}
	check(rt.heap_stats().data_pages==768 && delete(b[1])==nil && rt.heap_stats().data_pages==512,72)
	for i in ([2]int{0,2}) { for v in b[i] { check(v==u8(i+1),73) } }
	emit("Middle returned. Both ends intact.\r\n")
	if mode=="blocks" { rt.wait_any([]int{abi.SELF}) }
	if mode=="release" { check(delete(b[0])==nil && delete(b[2])==nil,74) }
}

run_heap :: proc() {
	check(rt.heap_stats().regions==0 && rt.heap_stats().data_pages==0,75)
	storage: rt.Args
	args:=rt.args(&storage)
	if len(args)==1 {
		switch args[0] {
		case "plain","closed","empty","live":
			switch args[0] {
			case "plain":
			case "empty":
				r,rc:=rt.private_memory({op=abi.REGION_RESERVE,bytes=abi.PAGE,alignment=abi.PAGE})
				check(rc==0,80)
				change(&r,abi.REGION_COMMIT,0,1)
				change(&r,abi.REGION_DECOMMIT,0,1)
			case:
				page,err:=make([]byte,abi.PAGE)
				check(err==nil,81)
				if args[0]=="closed" { check(delete(page)==nil,82) }
			}
			emit("Done.\r\n")
			return
		case "inspect":
			// A small ordinary allocation first. Keep only the enlarged
			// index live so the guest's complete bill can be checked.
			index: [dynamic]u64
			check(resize(&index,SMALL)==nil,5)
			generate(index[:],0)
			verify(index[:])
			check(reserve(&index,FULL)==nil && cap(index)==FULL,6)
			check(resize(&index,FULL)==nil,7)
			generate(index[:],SMALL)
			verify(index[:])
			emit("600000 offsets ready.\r\n")
			rt.wait_any([]int{abi.SELF})
			rt.exit(103)
		case "blocks","leave","release":
			blocks(args[0])
			return
		case "churn":
			emit("Heap active.\r\n")
			for { exercise_move(false,true) }
		case: rt.exit(76)
		}
	}
	exercise_expansion()
	exercise_context()
	exercise_index()
	for stable in ([2]bool{true,false}) {
		for zero in ([2]bool{true,false}) { exercise_move(stable,zero) }
	}
	exercise_publication()
	state:=rt.heap_stats()
	check(state.blocks+state.regions+state.data_pages+state.metadata_pages+state.idle_pages==0,77)
	check(state.copies>=2 && state.copied_bytes>=4*MIB && state.peak_pages>=3073,78)
	emit("Heap checks passed. Released.\r\n")
}
