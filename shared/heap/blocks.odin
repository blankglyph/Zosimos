package heap

import "base:runtime"
import "os:abi"

// On a small-object page, size tags grow from the beginning and aligned
// slots from the end. A zero tag marks a free slot. No link survives in
// returned data. Cache at most one completely idle page across the heap.
slots :: proc(stride: int) -> int { return PAGE/(stride+size_of(u16)) }

bytes_at :: proc(at: uintptr, size: int) -> []byte {
	return (cast([^]byte)at)[:size]
}

fill_slot :: proc(h: ^Heap, r: ^Region, b: ^Run, n: int, fresh, zero: bool) -> []byte {
	stride := int(b.stride)
	base := r.base+uintptr(b.offset)
	tags := cast([^]u16)base
	for i in 0..<slots(stride) {
		if tags[i] != 0 { continue }
		if !fresh && b.occupied == 0 { h.stats.idle_pages -= 1 }
		tags[i] = u16(n)
		b.occupied += 1
		r.live += 1
		h.stats.blocks += 1
		data := bytes_at(base+uintptr(PAGE-(i+1)*stride),n)
		if !fresh && zero { clear_bytes(data) }
		return data
	}
	panic("heap slot count")
}

clear_bytes :: proc(data: []byte) {
	for &v in data { v = 0 }
}

// Returns only completely idle storage. Selection and withdrawal have
// no deferred interval in which a new allocation can reuse the run.
trim :: proc(h: ^Heap) -> int {
	if h.stats.idle_pages == 0 { return 0 }
	for &r in h.regions {
		for i in 0..<r.count {
			b := record(&r,i)
			if b.stride != 0 && b.occupied == 0 {
				h.stats.idle_pages -= 1
				remove_run(h,&r,i)
				return 1
			}
		}
	}
	panic("heap idle count")
}

Location :: struct {
	region: ^Region,
	index, size: int,
	tag: ^u16,
}

locate :: proc(h: ^Heap, stable: bool, p: rawptr) -> (loc: Location, ok: bool) {
	address := uintptr(p)
	for &r in h.regions {
		if r.id == 0 || address < r.base || address >= r.base+uintptr(r.width) { continue }
		offset := int(address-r.base)
		lo, hi := 0, r.count
		for lo < hi {
			mid := (lo+hi)/2
			if int(record(&r,mid).offset) <= offset { lo = mid+1 } else { hi = mid }
		}
		if lo == 0 { return }
		b := record(&r,lo-1)
		if b.stable != stable { return }
		delta := offset-int(b.offset)
		if b.stride == 0 {
			if delta != 0 { return }
			return {&r,lo-1,int(b.size),nil},true
		}
		step := int(b.stride)
		if delta >= PAGE || delta%step != 0 { return }
		i := (PAGE-delta)/step-1
		if i < 0 || i >= slots(step) { return }
		tag := &((cast([^]u16)(r.base+uintptr(b.offset)))[i])
		if tag^ == 0 { return }
		return {&r,lo-1,int(tag^),tag},true
	}
	return
}

retire :: proc(h: ^Heap, loc: Location) {
	r := loc.region
	r.live -= 1
	h.stats.blocks -= 1
	if loc.tag != nil {
		loc.tag^ = 0
		b := record(r,loc.index)
		b.occupied -= 1
		if b.occupied != 0 { return }
		if r.live > 0 && h.stats.idle_pages == 0 {
			h.stats.idle_pages += 1
			return
		}
	}
	remove_run(h,r,loc.index)
	if r.live == 0 && r.count != 0 { trim(h) }
}

allocate :: proc(h: ^Heap, stable, zero: bool, n, alignment: int, can_retry: bool) -> ([]byte, int) {
	step := 0
	bytes := n
	if max(n,alignment) <= 1024 {
		step = 16
		for step < max(n,alignment) { step *= 2 }
		for &r in h.regions {
			for i in 0..<r.count {
				b := record(&r,i)
				if int(b.stride)==step && b.stable==stable && int(b.occupied)<slots(step) {
					return fill_slot(h,&r,b,n,false,zero),0
				}
			}
		}
		bytes = PAGE
	}
	align := max(alignment,PAGE)
	r: ^Region
	first, index: int
	search: for slack in ([2]bool{true,false}) {
		for &candidate in h.regions {
			if candidate.id == 0 { continue }
			at, i, ok := placement(&candidate,bytes,align,slack)
			if ok {
				r, first, index = &candidate,at,i
				break search
			}
		}
	}
	if r == nil {
		rc: int
		r,rc = open_region(h,rounded(bytes,PAGE),align)
		if rc != 0 { return nil,rc }
	}
	rc := insert(h,r,index,first,bytes,step,stable)
	// A distant fit may require a new mapping table. After rollback,
	// spend the single retry on a nearer fit only if there is no idle
	// page to reclaim. No caller is promised speculative headroom.
	if (rc == abi.REGION_LIMIT || rc == abi.REGION_BACKING) &&
	   can_retry && h.stats.idle_pages == 0 && first > 0 {
		at, i, fits := placement(r,bytes,align,false)
		if fits && at < first {
			h.stats.retries += 1
			first, index = at, i
			rc = insert(h,r,index,first,bytes,step,stable)
		}
	}
	if rc != 0 {
		if r.count == 0 { close_region(h,r) }
		return nil,rc
	}
	if step != 0 { return fill_slot(h,r,record(r,index),n,true,zero),0 }
	r.live += 1
	h.stats.blocks += 1
	return bytes_at(r.base+uintptr(first),n),0
}

IN_PLACE_BLOCKED :: 1 // internal, all provider refusals are negative

resize_here :: proc(h: ^Heap, loc: Location, p: rawptr, n, align: int, zero: bool) -> int {
	if uintptr(p)%uintptr(align) != 0 { return IN_PLACE_BLOCKED }
	r := loc.region
	b := record(r,loc.index)
	second := loc.size
	if loc.tag != nil {
		if n > int(b.stride) { return IN_PLACE_BLOCKED }
		loc.tag^ = u16(n)
	} else {
		before, after := rounded(loc.size,PAGE), rounded(n,PAGE)
		at := int(b.offset)
		if after > before {
			end := r.width-metadata(r.count)
			if loc.index+1 < r.count { end = int(record(r,loc.index+1).offset) }
			if after > end-at { return IN_PLACE_BLOCKED }
			rc := change(h,r,abi.REGION_COMMIT,at+before,after-before)
			if rc != 0 { return rc }
		} else if after < before {
			withdraw(h,r,at+after,before-after)
		}
		h.stats.data_pages += (after-before)/PAGE
		peak(h)
		b.size = u32(n)
		// Newly committed pages already arrive clear.
		second = before
	}
	if zero && n > loc.size && (loc.tag != nil || second > loc.size) {
		end := n if loc.tag != nil else min(second,n)
		clear_bytes(bytes_at(uintptr(p),end)[loc.size:])
	}
	return 0
}

attempt :: proc(h: ^Heap, stable, zero: bool, n, align: int, old: rawptr, before: int, can_retry: bool) -> ([]byte, int, Cause) {
	if old != nil {
		loc, valid := locate(h,stable,old)
		if !valid || before != 0 && before != loc.size { return nil,0,.Wrong_Owner }
		if n == 0 {
			retire(h,loc)
			return nil,0,.None
		}
		rc := resize_here(h,loc,old,n,align,zero)
		if rc == 0 { return bytes_at(uintptr(old),n),0,.None }
		if rc != IN_PLACE_BLOCKED { return nil,rc,cause_of(rc) }
		if stable { return nil,0,.Stable_Address }
		before_size := min(loc.size,n)
		data,status := allocate(h,false,zero,n,align,can_retry)
		if status != 0 { return nil,status,cause_of(status) }
		copy(data[:before_size],bytes_at(uintptr(old),before_size))
		// Inserting before the original can shift its metadata. Reacquire
		// by address while both allocations are still exclusively owned.
		current, found := locate(h,false,old)
		if !found { panic("heap lost source") }
		retire(h,current)
		h.stats.copies += 1
		h.stats.copied_bytes += before_size
		return data,0,.None
	}
	if n == 0 { return nil,0,.None }
	data,rc := allocate(h,stable,zero,n,align,can_retry)
	return data,rc,cause_of(rc)
}

dispatch :: proc(p: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr,
                 old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	owner := cast(^Owner)p
	h := owner.heap
	n, align := size,alignment
	zero := mode == .Alloc || mode == .Resize
	#partial switch mode {
	case .Query_Features:
		(cast(^runtime.Allocator_Mode_Set)old)^ = {.Alloc,.Alloc_Non_Zeroed,.Free,.Resize,.Resize_Non_Zeroed,.Query_Features}
		return nil,nil
	case .Free:
		n,align = 0,1
	case .Alloc,.Alloc_Non_Zeroed,.Resize,.Resize_Non_Zeroed:
		h.stats.last_request = n
	case: return nil,.Mode_Not_Implemented
	}
	cause: Cause
	rc: int
	if n < 0 || align < 1 || align&(align-1) != 0 {
		cause = .Invalid_Request
	} else if align > MAX_SPAN {
		cause = .Unsupported
	} else if n > MAX_SPAN-PAGE {
		cause = .Limit
	} else {
		for pass in 0..<2 {
			data: []byte
			data,rc,cause = attempt(h,owner.stable,zero,n,align,old,old_size,pass==0)
			if cause == .None { return data,nil }
			if pass > 0 || cause != .Limit && cause != .Backing && cause != .Stable_Address &&
			   cause != .Records && cause != .Address_Space { break }
			if trim(h) == 0 { break }
			h.stats.retries += 1
		}
	}
	h.failure = {h.failure.sequence+1,cause,mode,size,rc}
	if cause == .Wrong_Owner { return nil,.Invalid_Pointer }
	if cause == .Invalid_Request { return nil,.Invalid_Argument }
	return nil,.Out_Of_Memory
}
