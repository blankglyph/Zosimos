#+build !freestanding
package render

import "core:testing"
import "os:protocol"

// A separate ledger for each releasing owner, never one fungible count.
// The symbolic rows model a single protected acquisition at the owner's
// boundary. They do not assert that the installed path owns such a hold.
Hold :: enum {
	View_A,View_B,Writer,Scene,Private,Output,Old_Scene,
	View_A_Object,View_B_Object,Writer_Object,Scene_Object,Output_Object,Old_Object,
	Writer_Map,Scene_Map,Output_Map,Old_Map,Private_Map,
	Application,Loader,Child,Build,Lease,Window,Generation,Event,Submit,
	Status,Cancel,Control,Reply,Request,Protected,Readiness,Wait,Checkpoint,
	Extent,Standby,Replacement,
}

unit :: proc(r: Hold) -> Resource {
	if r <= .Old_Scene { return .Frames }
	if r <= .Old_Object { return .Objects }
	if r <= .Private_Map { return .Grants }
	if r <= .Child { return .Tasks }
	if r <= .Lease { return .Builds }
	if r == .Window || r == .Checkpoint { return .Windows }
	if r <= .Cancel { return .Routes }
	if r == .Request || r == .Protected { return .Requests }
	if r == .Extent || r == .Standby { return .Frames }
	if r == .Replacement { return .Tasks }
	return .Handles
}

@(test)
each_refusal_and_owner_loss_refunds_its_exact_receipts :: proc(t: ^testing.T) {
	price := [Hold]int{}
	for &value in price { value = 1 }
	price[.View_A] = buffer_frames(protocol.LARGE_VIEW_PAGES)
	price[.View_B] = price[.View_A]
	price[.Writer] = buffer_frames(protocol.CLIENT_PAGES)
	price[.Private] = price[.Writer]
	price[.Scene] = buffer_frames(protocol.CLIENT_SCENE_PAGES)
	price[.Old_Scene] = price[.Scene]
	price[.Output] = buffer_frames(protocol.FINAL_PAGES)
	steady := price[.View_A]+price[.View_B]+price[.Writer]+price[.Private]+price[.Scene]+price[.Output]
	testing.expect(t,steady == 5137 && steady+price[.Old_Scene] == 6784)
	testing.expect(t,int(Hold.Old_Object)-int(Hold.View_A_Object)+1 == 6)
	for boundary in 0..<len(price) {
		for lost in ([]bool{false,true}) {
			owners: [Hold]Capacity
			rows: [Hold][2]Charge
			receipts: [Hold][1]Receipt
			base: [Hold][1]Receipt
			for &c,r in owners {
				// The existing user always keeps one ordinary charge.
				c.charges = rows[r][:]
				c.limits.session[.Records] = 2
				c.limits.session[unit(r)] = 1+price[r]
				c.limits.client = c.limits.session
				c.limits.recovery[.Records] = 1
				c.limits.recovery[unit(r)] = price[r]
				one: [1]Resources
				one[0][unit(r)] = 1
				testing.expect(t,reserve_capacity(&c,1,.Ordinary,one[:],base[r][:]) == {})
			}
			for i in 0..=boundary {
				r := Hold(i)
				c := &owners[r]
				need: [1]Resources
				need[0][unit(r)] = price[r]
				if i == boundary && !lost {
					c.limits.recovery[unit(r)] -= 1
					c.limits.session[unit(r)] -= 1
					testing.expect(t,reserve_capacity(c,2,.Recovery,need[:],receipts[r][:]).scope == .Protected)
					testing.expect(t,receipts[r][0] == {})
				} else {
					testing.expect(t,reserve_capacity(c,2,.Recovery,need[:],receipts[r][:]) == {})
					extra: [1]Receipt
					testing.expect(t,reserve_capacity(c,2,.Recovery,need[:],extra[:]).scope == .Protected)
				}
			}
			// Cancellation stops new work. Hold the old scene through
			// its last read, even if the producing controller has died.
			for i := boundary; i >= 0; i -= 1 {
				r := Hold(i)
				if r == .Old_Scene || receipts[r][0] == {} { continue }
				testing.expect(t,release_capacity(&owners[r],receipts[r][0]))
				testing.expect(t,!release_capacity(&owners[r],receipts[r][0]))
			}
			if old := receipts[.Old_Scene][0]; old != {} {
				testing.expect(t,rows[.Old_Scene][1].cost[.Frames] == 1647)
				testing.expect(t,release_capacity(&owners[.Old_Scene],old))
			}
			for &c,r in owners {
				testing.expect(t,rows[r][0].receipt == base[r][0] && rows[r][1] == {})
				testing.expect(t,release_capacity(&c,base[r][0]) && rows[r] == {})
			}
		}
	}
}
