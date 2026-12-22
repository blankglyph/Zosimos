#+build !freestanding
package render

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
buffer_cost_includes_each_leaf_table :: proc(t: ^testing.T) {
	testing.expect_value(t, buffer_frames(abi.LEAF_PAGES), abi.LEAF_PAGES+1)
	testing.expect_value(t, buffer_frames(abi.LEAF_PAGES+1), abi.LEAF_PAGES+3)
	testing.expect_value(t, buffer_frames(2025), 2029)
	costs: [2]Resources
	for n in ([]int{-1,0,2049,max(int)}) {
		testing.expect(t, !buffer_costs([]int{1,n},2048,costs[:]))
	}
	testing.expect(t, !buffer_costs(nil,2048,nil))
	testing.expect(t, !buffer_costs([]int{1},2048,costs[:]))
	testing.expect(t, buffer_costs([]int{1,2048},2048,costs[:]))
	testing.expect(t, costs[0][.Objects] == 1 && costs[0][.Frames] == 2 && costs[1][.Frames] == 2052)
}

@(test)
capacity_checks_each_resource_before_committing_any :: proc(t: ^testing.T) {
	for r in Resource {
		if r == .Records { continue }
		for scope in ([]Refusal_Scope{.Session,.Client}) {
			slots: [3]Charge
			c := Capacity{charges=slots[:]}
			c.limits.session[.Records], c.limits.session[r] = 3, 3
			c.limits.client = c.limits.session
			if scope == .Client { c.limits.client[r] = 2 } else { c.limits.session[r] = 2 }
			ids: [3]Receipt
			cost: [2]Resources
			cost[0][r], cost[1][r] = 1, 1
			testing.expect(t, reserve_capacity(&c,1,.Ordinary,cost[:1],ids[:1]) == {})
			before, old := slots, ids
			err := reserve_capacity(&c,1,.Ordinary,cost[:],ids[1:])
			testing.expect(t, err == Refusal{scope,r})
			testing.expect(t, slots == before && ids == old && c.last == 1)
			testing.expect(t, reserve_capacity(&c,1,.Ordinary,cost[:1],ids[1:2]) == {})
			last := reserve_capacity(&c,2,.Ordinary,cost[:1],ids[2:])
			testing.expect(t, (last == {}) == (scope == .Client))
		}
	}
}

@(test)
views_retire_independently_of_their_owner_and_build :: proc(t: ^testing.T) {
	slots: [3]Charge
	limit := #partial Resources{.Records=3,.Windows=2,.Tasks=1,.Builds=1,.Sessions=1,.Handles=3,.Grants=2}
	c := Capacity{charges=slots[:],limits={session=limit,client=limit}}
	job := #partial Resources{.Sessions=1,.Tasks=1,.Builds=1,.Handles=1}
	view := #partial Resources{.Windows=1,.Handles=1,.Grants=1}
	ids: [3]Receipt
	testing.expect(t, reserve_capacity(&c,7,.Ordinary,[]Resources{job,view,view},ids[:]) == {})
	old := ids[1]
	testing.expect(t, !release_capacity(&c,{8,old.serial}) && release_capacity(&c,old))
	testing.expect(t, reserve_capacity(&c,8,.Ordinary,[]Resources{job},ids[1:2]) == Refusal{.Session,.Sessions})
	testing.expect(t, reserve_capacity(&c,7,.Ordinary,[]Resources{view},ids[1:2]) == {})
	testing.expect(t, ids[1] != old && !release_capacity(&c,old))
	testing.expect(t, slots[0].receipt == ids[0] && slots[2].receipt == ids[2])
	for id in ids { testing.expect(t, release_capacity(&c,id) && !release_capacity(&c,id)) }
	testing.expect(t, slots == {})
}

@(test)
protected_operations_coexist_with_a_pinned_reader :: proc(t: ^testing.T) {
	slots: [5]Charge
	session := #partial Resources{.Records=5,.Objects=4,.Frames=8,.Requests=1,.Windows=1}
	control := #partial Resources{.Records=1,.Requests=1}
	restore := #partial Resources{.Records=2,.Objects=1,.Frames=2,.Windows=1}
	recovery := #partial Resources{.Records=1,.Objects=1,.Frames=2}
	c := Capacity{charges=slots[:],limits={session,session,control,restore,recovery}}
	ids: [5]Receipt
	image := #partial Resources{.Objects=1,.Frames=2}
	request := #partial Resources{.Requests=1}
	view := #partial Resources{.Windows=1}
	testing.expect(t, reserve_capacity(&c,1,.Ordinary,[]Resources{image},ids[:1]) == {})
	lease: protocol.Frame_Lease
	id, ok := protocol.begin_frame_write(&lease, 1, 8)
	testing.expect(t, ok && protocol.submit_frame(&lease,id) && protocol.accept_frame(&lease,id,[]int{3}))
	// An unused image would fit, but its record is promised to another operation.
	testing.expect(t, reserve_capacity(&c,2,.Ordinary,[]Resources{image},ids[1:2]) == Refusal{.Session,.Records})
	testing.expect(t, reserve_capacity(&c,2,.Restore,[]Resources{image,image},ids[1:3]) == Refusal{.Protected,.Objects})
	testing.expect(t, reserve_capacity(&c,2,.Recovery,[]Resources{image},ids[1:2]) == {})
	testing.expect(t, reserve_capacity(&c,3,.Restore,[]Resources{view,image},ids[2:4]) == {})
	testing.expect(t, reserve_capacity(&c,4,.Control,[]Resources{request},ids[4:]) == {})
	testing.expect(t, protocol.finish_frame_read(&lease,id,3) && protocol.collect_frame_release(&lease,id))
	// Storage stays charged even when the lease becomes reusable.
	testing.expect(t, reserve_capacity(&c,2,.Ordinary,[]Resources{image},ids[:1]) == Refusal{.Session,.Records})
	testing.expect(t, release_capacity(&c,ids[0]))
	testing.expect(t, reserve_capacity(&c,2,.Ordinary,[]Resources{image},ids[:1]) == {})
}

@(test)
invalid_capacity_or_receipt_exhaustion_fails_closed :: proc(t: ^testing.T) {
	slots: [2]Charge
	limit := #partial Resources{.Records=2,.Frames=max(int)}
	c := Capacity{charges=slots[:],limits={session=limit,client=limit}}
	ids: [2]Receipt
	cost := #partial Resources{.Frames=max(int)}
	testing.expect(t, reserve_capacity(&c,0,.Ordinary,[]Resources{cost},ids[:1]).scope == .Invalid)
	for invalid in ([]Resources{{},#partial Resources{.Records=1},#partial Resources{.Frames=-1}}) {
		testing.expect(t, reserve_capacity(&c,1,.Ordinary,[]Resources{invalid},ids[:1]).scope == .Invalid)
	}
	c.limits.control[.Records] = 3
	testing.expect(t, reserve_capacity(&c,1,.Ordinary,[]Resources{cost},ids[:1]).scope == .Invalid)
	c.limits.control = {}
	c.limits.session[.Records] = 3
	testing.expect(t, reserve_capacity(&c,1,.Ordinary,[]Resources{cost},ids[:1]).scope == .Invalid)
	c.limits.session = limit
	testing.expect(t, reserve_capacity(&c,1,.Ordinary,[]Resources{cost,cost},ids[:]) == Refusal{.Session,.Frames})
	c.last = max(u64)-1
	testing.expect(t, reserve_capacity(&c,1,.Ordinary,[]Resources{cost,cost},ids[:]).scope == .Exhausted)
	testing.expect(t, slots == {} && ids == {})
}

@(test)
a_retained_grant_outlives_a_replaced_view :: proc(t: ^testing.T) {
	slots: [3]Charge
	limit := #partial Resources{.Records=3,.Windows=1,.Routes=1,.Grants=1}
	c := Capacity{charges=slots[:],limits={session=limit,client=limit}}
	view := #partial Resources{.Windows=1,.Routes=1}
	read := #partial Resources{.Grants=1}
	ids: [2]Receipt
	testing.expect(t, reserve_capacity(&c,1,.Ordinary,[]Resources{view,read},ids[:]) == {})
	testing.expect(t, release_capacity(&c,ids[0]))
	testing.expect(t, reserve_capacity(&c,2,.Ordinary,[]Resources{view},ids[:1]) == {})
	held := ids[1]
	testing.expect(t, reserve_capacity(&c,2,.Ordinary,[]Resources{read},ids[1:]) == Refusal{.Session,.Grants})
	testing.expect(t, ids[1] == held && release_capacity(&c,held))
	testing.expect(t, reserve_capacity(&c,2,.Ordinary,[]Resources{read},ids[1:]) == {})
}
