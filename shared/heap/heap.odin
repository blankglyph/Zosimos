// Private, single-threaded Odin allocator. The kernel knows only regions.
// The heap and both allocator handles must stay at fixed addresses.
package heap

import "base:runtime"
import "os:abi"

Provider :: #type proc "contextless" (request: abi.Region_Request) -> (reply: abi.Region_Result, rc: int)

Cause :: enum {
	None, Invalid_Request, Wrong_Owner, Address_Space, Records, Limit, Backing,
	Stable_Address, Unsupported, Protocol,
}

Failure :: struct {
	sequence: u64,
	cause: Cause,
	mode: runtime.Allocator_Mode,
	bytes, status: int,
}

advice :: proc "contextless" (cause: Cause) -> string {
	switch cause {
	case .None:           return ""
	case .Invalid_Request: return "Check allocation size and alignment."
	case .Wrong_Owner:    return "Check the pointer, size and original allocator."
	case .Address_Space:  return "No contiguous space. Request a smaller block."
	case .Records:        return "No region slots. Release unused reservations."
	case .Limit:          return "Memory limit. Free space and retry."
	case .Backing:        return "Insufficient backing. Free memory and retry."
	case .Stable_Address: return "Cannot grow here. Use a new buffer or keep the old one."
	case .Unsupported:    return "Check alignment and private memory support."
	case .Protocol:       return "Check the memory provider and reservation lifetime."
	}
	return ""
}

Stats :: struct {
	regions, blocks, idle_pages: int,
	data_pages, metadata_pages, peak_pages: int,
	last_request, copies, copied_bytes, retries: int,
}

Owner :: struct {
	heap: ^Heap,
	stable: bool,
}

Heap :: struct {
	provider: Provider,
	preferred_bytes: int,
	movable, stable: Owner,
	regions: [48]Region,
	stats: Stats,
	failure: Failure,
}

DEFAULT_BYTES :: 256 << 20
PAGE :: abi.PAGE
MAX_SPAN :: 1 << 30

// Bind once, before first use. No virtual or physical pages are requested.
init :: proc "contextless" (h: ^Heap, provider: Provider, preferred_bytes := DEFAULT_BYTES) {
	context = runtime.default_context()
	assert(h.provider == nil && provider != nil)
	assert(preferred_bytes >= 2*PAGE && preferred_bytes <= MAX_SPAN && preferred_bytes%PAGE == 0)
	h.provider = provider
	h.preferred_bytes = preferred_bytes
	h.movable = {h, false}
	h.stable = {h, true}
}

allocator :: proc "contextless" (h: ^Heap, stable := false) -> runtime.Allocator {
	return {dispatch, &h.stable if stable else &h.movable}
}

Region :: struct {
	id, revision: u64,
	base: uintptr,
	width, count, live: int,
}

// Sorted by increasing offset, stored from the reservation's high end down.
// Each occupied page run owns one record. Gaps need no record. Freeing an
// interior run can only reduce metadata, even at zero available frames.
Run :: struct {
	offset, size: u32,
	stride, occupied: u16, // stride zero means a dedicated run of pages
	stable: bool,
}
#assert(PAGE%size_of(Run) == 0)

record :: proc(r: ^Region, index: int) -> ^Run {
	return cast(^Run)(r.base + uintptr(r.width-(index+1)*size_of(Run)))
}

rounded :: proc(n, alignment: int) -> int {
	return (n+alignment-1) &~ (alignment-1)
}

metadata :: proc(count: int) -> int {
	return rounded(count*size_of(Run), PAGE)
}

placement :: proc(r: ^Region, bytes, alignment: int, slack: bool) -> (offset, index: int, ok: bool) {
	limit := r.width-metadata(r.count+1)
	if r.count > 0 {
		last := record(r,r.count-1)
		if int(last.offset)+rounded(int(last.size),PAGE) > limit { return }
	}
	at := 0
	for i in 0..=r.count {
		next := limit
		if i < r.count { next = int(record(r,i).offset) }
		first := rounded(int(r.base)+at,alignment)-int(r.base)
		if next-first >= span(bytes,slack) { return first,i,true }
		if i < r.count {
			b := record(r,i)
			at = max(at, int(b.offset)+span(int(b.size),slack))
		}
	}
	return
}

span :: proc(size: int, slack: bool) -> int {
	used := rounded(size,PAGE)
	return used*4 if slack && used >= 256<<10 else used
}

cause_of :: proc(rc: int) -> Cause {
	switch rc {
	case 0: return .None
	case abi.REGION_BACKING: return .Backing
	case abi.REGION_LIMIT: return .Limit
	case abi.REGION_GAP: return .Address_Space
	case abi.REGION_RECORDS: return .Records
	case abi.REGION_UNSUPPORTED: return .Unsupported
	case: return .Protocol
	}
}

change :: proc(h: ^Heap, r: ^Region, op: u64, offset, bytes: int) -> int {
	answer, rc := h.provider({op=op,id=r.id,revision=r.revision,offset=u64(offset),bytes=u64(bytes)})
	if rc == 0 { r.revision = answer.revision }
	return rc
}

// Only the allocator has the reservation IDs. All changes are synchronous.
// Withdrawal of a validated live extent cannot need resources. An unexpected
// provider failure here is an invariant violation, never a failed resize
// reported after the original has already been retired.
withdraw :: proc(h: ^Heap, r: ^Region, offset, bytes: int) {
	if bytes == 0 { return }
	rc := change(h,r,abi.REGION_DECOMMIT,offset,bytes)
	if rc != 0 { panic("heap withdrawal lost ownership") }
}

close_region :: proc(h: ^Heap, r: ^Region) {
	if change(h,r,abi.REGION_RELEASE,0,0) != 0 { panic("heap release lost ownership") }
	h.stats.regions -= 1
	r^ = {}
}

open_region :: proc(h: ^Heap, bytes, alignment: int) -> (^Region, int) {
	required := bytes + PAGE
	if required > MAX_SPAN { return nil,abi.REGION_LIMIT }
	for &r in h.regions {
		if r.id != 0 { continue }
		width := max(required,h.preferred_bytes)
		for {
			reply, rc := h.provider({op=abi.REGION_RESERVE,bytes=u64(width),alignment=u64(alignment)})
			if rc == abi.REGION_GAP && width > required {
				width = required
				continue
			}
			if rc != 0 { return nil,rc }
			r = {id=reply.id,revision=reply.revision,base=uintptr(reply.base),width=width}
			h.stats.regions += 1
			return &r,0
		}
	}
	return nil,abi.REGION_RECORDS
}

peak :: proc(h: ^Heap) {
	h.stats.peak_pages = max(h.stats.peak_pages,h.stats.data_pages+h.stats.metadata_pages)
}

insert :: proc(h: ^Heap, r: ^Region, i, offset, bytes, stride: int, stable: bool) -> int {
	old_meta, new_meta := metadata(r.count), metadata(r.count+1)
	if new_meta > old_meta {
		rc := change(h,r,abi.REGION_COMMIT,r.width-new_meta,PAGE)
		if rc != 0 { return rc }
	}
	length := rounded(bytes,PAGE)
	if rc := change(h,r,abi.REGION_COMMIT,offset,length); rc != 0 {
		withdraw(h,r,r.width-new_meta,new_meta-old_meta)
		return rc
	}
	for j := r.count; j > i; j -= 1 { record(r,j)^ = record(r,j-1)^ }
	record(r,i)^ = {offset=u32(offset),size=u32(bytes),stride=u16(stride),stable=stable}
	r.count += 1
	h.stats.metadata_pages += (new_meta-old_meta)/PAGE
	h.stats.data_pages += length/PAGE
	peak(h)
	return 0
}

remove_run :: proc(h: ^Heap, r: ^Region, i: int) {
	b := record(r,i)^
	n := rounded(int(b.size),PAGE)
	withdraw(h,r,int(b.offset),n)
	h.stats.data_pages -= n/PAGE
	old := metadata(r.count)
	r.count -= 1
	for j in i..<r.count { record(r,j)^ = record(r,j+1)^ }
	next := metadata(r.count)
	withdraw(h,r,r.width-old,old-next)
	h.stats.metadata_pages -= (old-next)/PAGE
	if r.count == 0 { close_region(h,r) }
}
