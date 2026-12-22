package compositor

import "os:tiling"

// The fixed grid supplies two identities. Model a replacement on a
// wider output. Swap the numeric names to expose accidental ID reuse.
probe_layout_recovery :: proc "contextless" (a, b: Window_Id) -> bool {
	ws := Mode_Workspace{id=1,scene=3,output=7,applied=.Tiling,visibility=.Visible}
	scene := Frame_Scene{layout={generation=3}}
	frames := []Frame_Binding{{a,1,{38,56},0,false,{}},{b,2,{28,56},1,false,{}}}
	order := []Frame_Position{{b,{40,0}},{a,{0,0}}}
	metrics := Frame_Metrics{1,2,3,6,100}
	if !arrange_frames(&scene,3,0,{70,60},{0,0,70,60},metrics,frames,order) ||
	   !choose_tiles(&ws,{layout=tiling.RECURSIVE}) ||
	   !remember_layout(&ws,&scene,[]Mode_Member{{window=a},{window=b}}) { return false }
	tree: tiling.Split_State
	windows := []tiling.Window{{id=u64(a),minimum={40,1}},{id=u64(b),minimum={30,1}}}
	input := tiling.Input{tiling.Rect(scene.work),windows[:1],0}
	tiles: [2]tiling.Rect
	if tiling.plan_split(&tree,input,{action=.Begin,window=u64(a)},tiles[:1]) != .Ok { return false }
	input.windows = windows
	if tiling.plan_split(&tree,input,{action=.Insert,target=u64(a),window=u64(b),share=600},tiles[:]) != .Ok ||
	   tiles[0].width != 40 { return false }
	clients := []Recovery_Client{{11,{3,1,a},false},{22,{3,2,b},false}}
	stamp := Layout_Revision{10,3,1,1}
	saved: Layout_Checkpoint
	buf: [tiling.RECOVERY_BYTES]u8
	n := tiling.save_policy(ws.preference,&tree,[]u64{u64(a),u64(b)},buf[:])
	if n == 0 || !checkpoint_layout(&saved,stamp,&ws,&scene,clients,9) ||
	   !checkpoint_policy(&saved,stamp,9,tiling.RECOVERY_FORMAT,buf[:n]) { return false }

	clients[0],clients[1] = {22,{4,8,a},false},{11,{4,7,b},false}
	plan: Recovery_Plan
	if recover_layout(&plan,&saved,10,4,1,{0,0,100,60},clients) != .Saved ||
	   plan.stack[0].key != u64(a) || plan.members[0].window != b { return false }
	// Basic recovery with a delayed peer owes the layout policy no wait.
	fresh := Frame_Scene{layout={generation=4}}
	ready := []Frame_Binding{{b,5,{38,56},0,false,{}}}
	if !recovery_scene(&fresh,&plan,{100,60},metrics,ready) || fresh.layout.count != 1 ||
	   frame_hit(&fresh,{10,10}).hit.window != b { return false }
	buf = {}
	n = recover_policy(&saved,plan.source,9,tiling.RECOVERY_FORMAT,buf[:])
	settings, recovered, ok := tiling.load_policy(buf[:n],plan.slots[:saved.count])
	windows[0].id, windows[1].id = u64(b),u64(a)
	input.work = tiling.Rect(plan.work)
	return ok && settings == ws.preference && tiling.plan_split(&recovered,input,{},tiles[:]) == .Ok &&
	       tiles[0].width == 60 && tiles[1].width == 40
}
