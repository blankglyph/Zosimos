#+build !freestanding
package compositor

import "core:testing"
import "os:tiling"

@(test)
layout_recovery_retains_the_preferred_ratio_and_remaps_clients :: proc(t: ^testing.T) {
	testing.expect(t,probe_layout_recovery(9,10))
}

@(private)
checkpoint_fixture :: proc(t: ^testing.T) -> (Mode_Workspace,Frame_Scene,Layout_Checkpoint,[2]Recovery_Client) {
	ws, scene := start_tiled(t)
	scene.layout.windows[0].group = 4
	live := [2]Recovery_Client{{21,{3,1,10},false},{22,{3,2,9},false}}
	saved: Layout_Checkpoint
	stamp := Layout_Revision{8,3,ws.base,1}
	testing.expect(t,checkpoint_layout(&saved,stamp,&ws,&scene,live[:],17))
	return ws,scene,saved,live
}

@(test)
inflight_or_discarded_changes_never_replace_the_confirmed_record :: proc(t: ^testing.T) {
	ws, scene, saved, live := checkpoint_fixture(t)
	original := saved
	testing.expect(t,maximize_tile(&ws,10))
	req, ok := mode_request(&ws,&scene,{})
	ticket := next_tile_ticket(&ws)
	ready := []Frame_Binding{{10,5,{98,56},1,false,{}}}
	testing.expect(t,ok && stage_mode(&ws,&scene,{},&req,[]tiling.Rect{{0,0,100,60}},ready,ticket))
	next := saved.stamp
	next.revision += 1
	testing.expect(t,!checkpoint_layout(&saved,next,&ws,&ws.candidate,live[:],17))
	testing.expect(t,finish_mode(&ws,&scene,ticket,false))
	testing.expect(t,!checkpoint_layout(&saved,next,&ws,&scene,live[:],17) && saved == original)
	testing.expect(t,!checkpoint_layout(&saved,original.stamp,&ws,&scene,live[:],17))
}

@(test)
optional_policy_data_is_immutable_and_bound_to_one_confirmed_revision :: proc(t: ^testing.T) {
	ws, scene, saved, live := checkpoint_fixture(t)
	stamp := saved.stamp
	buf: [POLICY_CAPACITY+1]u8
	buf[0] = 42
	testing.expect(t,!checkpoint_policy(&saved,stamp,17,1,buf[:]))
	testing.expect(t,!checkpoint_policy(&saved,stamp,18,1,buf[:1]))
	testing.expect(t,checkpoint_policy(&saved,stamp,17,1,buf[:1]))
	buf[0] = 0
	testing.expect(t,!checkpoint_policy(&saved,stamp,17,1,buf[:1]))
	testing.expect(t,recover_policy(&saved,stamp,18,1,buf[:]) == 0 && recover_policy(&saved,stamp,17,2,buf[:]) == 0)
	testing.expect(t,recover_policy(&saved,stamp,17,1,buf[:]) == 1 && buf[0] == 42)
	hide_tile(t,&ws,&scene,9)
	live[1].minimized = true
	next := Layout_Revision{8,3,ws.base,1}
	testing.expect(t,checkpoint_layout(&saved,next,&ws,&scene,live[:],17) && saved.policy == {})
	testing.expect(t,!checkpoint_policy(&saved,stamp,17,1,buf[:1]) && recover_policy(&saved,next,17,1,buf[:]) == 0)
}

@(test)
hidden_window_stays_hidden_and_replacement_cannot_inherit_a_closed_slot :: proc(t: ^testing.T) {
	ws, scene, saved, live := checkpoint_fixture(t)
	hide_tile(t,&ws,&scene,9)
	live[1].minimized = true
	testing.expect(t,checkpoint_layout(&saved,{8,3,ws.base,1},&ws,&scene,live[:]))
	clients := []Recovery_Client{{57,{5,27,10},false},{22,{5,26,41},false}}
	plan: Recovery_Plan
	testing.expect(t,recover_layout(&plan,&saved,8,5,1,{5,10,72,40},clients) == .Saved)
	testing.expect(t,plan.visible == 1 && plan.count == 2 && plan.members[0].minimized &&
	               plan.members[0].suspended_owner == 26 && plan.slots[0] == 0 && plan.slots[1] == 41)
	testing.expect(t,plan.floating[0] == ws.floating[1] && plan.floating[1] == {} &&
	               plan.stack[0] == Placement{10,1,0,{5,10,72,40}})
	fresh := Frame_Scene{layout={generation=5}}
	testing.expect(t,!recovery_scene(&fresh,&plan,{100,60},scene.metrics,[]Frame_Binding{{41,1,{10,10},0,false,{}}}))
}

@(test)
broken_or_absent_state_has_independent_fallbacks :: proc(t: ^testing.T) {
	_, _, saved, _ := checkpoint_fixture(t)
	clients := []Recovery_Client{{21,{4,1,33},false},{22,{4,2,34},false}}
	plan: Recovery_Plan
	work := saved.members[0].area
	buf: [POLICY_CAPACITY]u8
	testing.expect(t,checkpoint_policy(&saved,saved.stamp,17,1,[]u8{99,0,0,0}))
	testing.expect(t,recover_layout(&plan,&saved,8,4,1,work,clients) == .Saved)
	n := recover_policy(&saved,plan.source,17,1,buf[:])
	_, _, parsed := tiling.load_policy(buf[:n],plan.slots[:saved.count])
	testing.expect(t,!parsed && plan.stack[0].group == 4)
	saved.policy.count = max(int)
	testing.expect(t,recover_policy(&saved,plan.source,17,1,buf[:]) == 0)
	testing.expect(t,recover_layout(&plan,&saved,8,4,1,work,clients) == .Saved && plan.stack[0].key == 34)
	saved.members[0].stack = saved.members[1].stack
	testing.expect(t,recover_layout(&plan,&saved,8,4,1,work,clients) == .Defaults && plan.source == {})
	testing.expect(t,plan.stack[0].key == 33 && plan.stack[0].group == 0 && plan.floating[0] == {})
	saved.count = max(int)
	testing.expect(t,recover_layout(&plan,&saved,8,4,1,work,clients) == .Defaults)
	clients[0].minimized = true
	testing.expect(t,recover_layout(&plan,nil,8,4,1,work,clients) == .Defaults && plan.visible == 1)
}

@(test)
recovery_rechecks_session_workspace_generation_and_live_associations :: proc(t: ^testing.T) {
	_, scene, saved, live := checkpoint_fixture(t)
	plan: Recovery_Plan
	testing.expect(t,recover_layout(&plan,&saved,8,3,1,scene.work,live[:]) == .Invalid)
	for &c in live { c.key.scene = 4 }
	testing.expect(t,recover_layout(&plan,&saved,9,4,1,scene.work,live[:]) == .Defaults && plan.source == {})
	testing.expect(t,recover_layout(&plan,&saved,8,4,2,scene.work,live[:]) == .Defaults && plan.source == {})
	before := plan
	testing.expect(t,recover_layout(&plan,&saved,8,4,1,{},live[:]) == .Invalid)
	live[1].association = live[0].association
	testing.expect(t,recover_layout(&plan,&saved,8,4,1,scene.work,live[:]) == .Invalid && plan == before)
}

@(test)
late_client_rejoins_in_stack_order_on_smaller_output :: proc(t: ^testing.T) {
	_, scene, saved, live := checkpoint_fixture(t)
	for &c in live { c.key.scene = 6 }
	plan: Recovery_Plan
	testing.expect(t,recover_layout(&plan,&saved,8,6,1,{5,3,65,42},live[:]) == .Saved)
	fresh := Frame_Scene{layout={generation=6}}
	ready := []Frame_Binding{{10,51,{48,56},1,false,{}},{9,52,{48,56},0,false,{}}}
	testing.expect(t,recovery_scene(&fresh,&plan,{70,45},scene.metrics,ready[:1]))
	original := fresh
	testing.expect(t,!recovery_scene(&fresh,&plan,{70,45},scene.metrics,ready))
	testing.expect(t,!recovery_scene(&fresh,&plan,{70,45},scene.metrics,ready[1:],1) && fresh == original)
	testing.expect(t,recovery_scene(&fresh,&plan,{70,45},scene.metrics,ready,1))
	testing.expect(t,fresh.layout.windows[0].key == 9 && fresh.layout.windows[0].group == 4 &&
	               fresh.views[0].mapping == 52 && fresh.views[1].mapping == 51)
	for p in fresh.layout.windows[:2] {
		testing.expect(t,p.area.x >= 5 && p.area.y >= 3 && fits(p.area,{70,45}))
	}
}
