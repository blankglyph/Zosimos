#+build !freestanding
package heap

import "core:testing"
import "base:runtime"
import "os:abi"

// A checked provider with a page budget and non-repeating revisions. Poison
// withdrawn pages so even successful reads in the host process cannot hide
// metadata in them. Use one test because all calls share this fixture.
Bank :: struct {
	region: [4]abi.Region_Result,
	backed: [4][512]bool,
	pages, limit, slots, next, requests: int,
}
backing: [4][514*PAGE]byte
bank: Bank

provide :: proc "contextless" (q: abi.Region_Request) -> (abi.Region_Result,int) {
	context = runtime.default_context()
	bank.requests += 1
	if q.op == abi.REGION_RESERVE {
		for &r,i in bank.region {
			if r.id != 0 || i >= bank.slots { continue }
			if q.bytes > 512*PAGE { return {},abi.REGION_GAP }
			base := rounded(int(uintptr(&backing[i][0])),int(q.alignment))
			assert(q.alignment <= 2*PAGE)
			bank.next += 1
			r = {id=u64(bank.next),revision=1,base=u64(base),bytes=q.bytes}
			return r,0
		}
		return {},abi.REGION_RECORDS
	}
	for &r,i in bank.region {
		if r.id == 0 || r.id != q.id { continue }
		assert(q.revision == r.revision)
		if q.op == abi.REGION_RELEASE {
			assert(r.data == 0)
			r = {}
			return {},0
		}
		add := q.op == abi.REGION_COMMIT
		assert(add || q.op == abi.REGION_DECOMMIT)
		assert(q.bytes > 0 && q.offset+q.bytes <= r.bytes && (q.bytes|q.offset)%PAGE == 0)
		n := int(q.bytes)/PAGE
		if add && bank.pages+n > bank.limit { return {},abi.REGION_BACKING }
		for j in int(q.offset)/PAGE..<int(q.offset)/PAGE+n {
			assert(bank.backed[i][j] != add)
			bank.backed[i][j] = add
		}
		for &b in bytes_at(uintptr(r.base+q.offset),int(q.bytes)) { b = 0 if add else 0xdd }
		if add {
			r.data += u64(n)
			bank.pages += n
		} else {
			r.data -= u64(n)
			bank.pages -= n
		}
		r.revision += 1
		return r,0
	}
	panic("unknown reservation")
}

@(test)
heap_lifecycle :: proc(t: ^testing.T) {
	bank = {slots=1,limit=1}
	h: Heap
	init(&h,provide,16*PAGE)
	a,s := allocator(&h),allocator(&h,true)
	testing.expect(t,bank.requests==0)
	// A successful metadata commit followed by data refusal must unwind both.
	_,e := make([]u8,PAGE,a)
	testing.expect(t,e==.Out_Of_Memory && h.failure.cause==.Backing && bank.pages==0 && h.stats.regions==0)
	bank.limit = 1024
	x,ex := make([]u8,8*PAGE,s)
	y,ey := make([]u8,7*PAGE,a)
	testing.expect(t,ex==nil && ey==nil && h.stats.regions==1)
	x[0],y[0] = 11,12
	_,e = make([]u8,8*PAGE,a)
	testing.expect(t,e==.Out_Of_Memory && h.failure.cause==.Records)
	testing.expect(t,delete(x,a)==.Invalid_Pointer && h.failure.cause==.Wrong_Owner)
	testing.expect(t,delete(y[1:],a)==.Invalid_Pointer)
	for zero in ([2]bool{false,true}) {
		err: runtime.Allocator_Error
		if zero { _,err = runtime.mem_resize(raw_data(x),len(x),9*PAGE,8,s) }
		else { _,err = runtime.non_zero_mem_resize(raw_data(x),len(x),9*PAGE,8,s) }
		testing.expect(t,err==.Out_Of_Memory && h.failure.cause==.Stable_Address && x[0]==11 && y[0]==12)
	}
	bank.slots = 2
	z,ez := make([]u8,8*PAGE,a)
	testing.expect(t,ez==nil && h.stats.regions==2)
	z[0]=42
	testing.expect(t,delete(y,a)==nil)
	xx,xe := runtime.mem_resize(raw_data(x),len(x),14*PAGE,8,s)
	testing.expect(t,xe==nil && raw_data(xx)==raw_data(x) && xx[0]==11 && z[0]==42)
	testing.expect(t,delete(xx,s)==nil && h.stats.regions==1)
	testing.expect(t,delete(z,a)==nil && h.stats.regions==0 && bank.pages==0)

	// A pending request to trim is a hint. It holds no addresses. Reuse
	// without a kernel revision change, then deliver the hint twice.
	anchor,_ := make([]byte,PAGE,a)
	first,_ := make([]byte,48,a)
	first[0]=123
	testing.expect(t,delete(first,a)==nil && h.stats.idle_pages==1)
	calls := bank.requests
	reused,_ := make([]byte,48,a)
	testing.expect(t,raw_data(first)==raw_data(reused) && reused[0]==0)
	reused[0]=234
	testing.expect(t,trim(&h)==0 && bank.requests==calls && reused[0]==234)
	testing.expect(t,delete(reused,a)==nil && trim(&h)==1 && trim(&h)==0)
	// One-page cache at exhaustion. Only an actual refund enables retry.
	idle,_ := make([]u8,64,a)
	testing.expect(t,delete(idle,a)==nil)
	bank.limit = bank.pages
	large,el := make([]u8,PAGE,a)
	testing.expect(t,el==nil && h.stats.retries==1 && bank.pages==bank.limit)
	_,e = make([]u8,PAGE,a)
	testing.expect(t,e==.Out_Of_Memory && h.stats.retries==1)
	seq := h.failure.sequence
	testing.expect(t,delete(anchor,a)==nil && delete(large,a)==nil && bank.pages==0)
	testing.expect(t,h.failure.sequence==seq && h.failure.cause==.Backing)

	// Grow the metadata array, remove alternating middle records under
	// pressure, then verify that all survivors still own the correct run.
	bank.limit=512
	h.preferred_bytes=512*PAGE
	blocks: [300][]u8
	for &b,i in blocks {
		b,e = make([]u8,PAGE,a)
		testing.expect(t,e==nil)
		b[0]=u8(i)
	}
	testing.expect(t,h.stats.metadata_pages==2)
	bank.limit=bank.pages
	for pass in 0..<2 {
		for b,i in blocks {
			if i%2==pass { testing.expect(t,b[0]==u8(i) && delete(b,a)==nil) }
		}
	}
	testing.expect(t,h.stats.regions==0 && h.stats.blocks==0 && bank.pages==0)

	// A repeatable mixed workload crosses slot sizes, pages, and alignment
	// boundaries. Compare every byte with independent per-block contents.
	bank.limit=96
	bank.slots=4
	h.preferred_bytes=48*PAGE
	live: [80][]byte
	seed := u32(441)
	for turn in 0..<4096 {
		seed = seed*1664525+1013904223
		i := int(seed>>16)%len(live)
		b := live[i]
		value := u8(i+1)
		for v in b { assert(v==value) }
		if len(b)>0 && seed%4==0 {
			testing.expect(t,delete(b,a)==nil)
			live[i]=nil
			continue
		}
		align := 1<<uint(i%14)
		n := 1+int(seed>>8)%(9000 if turn%3==0 else 1024)
		next,err := runtime.mem_resize(raw_data(b),len(b),n,align,a)
		if err!=nil {
			testing.expect(t,err==.Out_Of_Memory)
			for v in b { assert(v==value) }
			continue
		}
		testing.expect(t,len(next)==n && uintptr(raw_data(next))%uintptr(align)==0)
		if n<=len(b) { testing.expect(t,raw_data(next)==raw_data(b)) }
		for &v,j in next {
			assert(v==(value if j<len(b) else 0))
			v=value
		}
		live[i]=next
	}
	for b,i in live {
		for v in b { assert(v==u8(i+1)) }
		if len(b)>0 { testing.expect(t,delete(b,a)==nil) }
	}
	testing.expect(t,h.stats.regions==0 && h.stats.blocks==0 && bank.pages==0)
	// Retry only a different placement. A later stable extension can
	// require the neighbor to release that newly occupied headroom.
	bank = {slots=1,limit=66}
	small: Heap
	init(&small,pressure_provider,512*PAGE)
	stable := allocator(&small,true)
	left,le := make([]byte,256<<10,stable)
	testing.expect(t,le==nil)
	left[0]=23
	right,re := make([]byte,PAGE,allocator(&small))
	if !testing.expect(t,re==nil && small.stats.retries==1 && small.failure.sequence==0) { return }
	right[0]=35
	bank.limit+=1
	_,blocked := runtime.mem_resize(raw_data(left),len(left),len(left)+PAGE,1,stable)
	testing.expect(t,blocked==.Out_Of_Memory && small.failure.cause==.Stable_Address)
	testing.expect(t,right[0]==35 && delete(right,allocator(&small))==nil)
	extended,ee := runtime.mem_resize(raw_data(left),len(left),len(left)+PAGE,1,stable)
	testing.expect(t,ee==nil && raw_data(extended)==raw_data(left) && extended[0]==23)
	testing.expect(t,delete(extended,stable)==nil && bank.pages==0 && small.stats.retries==1)
}

// A distant address requires extra mapping storage on this provider.
// Simulate the difference even on a host whose tables are not observable.
pressure_provider :: proc "contextless" (q: abi.Region_Request) -> (abi.Region_Result,int) {
	if q.op==abi.REGION_COMMIT && q.offset==1<<20 { return {},abi.REGION_LIMIT }
	return provide(q)
}
