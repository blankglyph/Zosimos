package compositor

import "os:protocol"

// Use the live identity in an isolated copy of the routing scenario.
// No actual placement or input authority changes in the paired grid.
probe_placement :: proc "contextless" (window: Window_Id) -> bool {
	scene := Frame_Scene{layout={generation=7}}
	metrics := Frame_Metrics{4,24,24,48,125}
	image := protocol.Extent{660,344}
	live := []Frame_Binding{{window,1,image,0,true,{}}}
	order := []Frame_Position{{window,{-200,0}}}
	screen := protocol.Extent{1920,1080}
	work := protocol.Rect{20,40,1900,1040}
	if !arrange_frames(&scene,7,0,screen,work,metrics,live,order) { return false }
	pixel := Point{25,75}
	hit := confirmed_frame_hit(&scene,nil,pixel)
	if hit.hit != {window,{220,0},false,1} ||
	   !frame_hit(&scene,{25,45}).menu { return false }
	// Bring back without requesting an image. Until confirmation the
	// same output point has two possible meanings and is not deliverable.
	next := scene
	live[0].park = false
	if !arrange_frames(&next,7,1,screen,work,metrics,live,order) ||
	   confirmed_frame_hit(&scene,&next,pixel) != {} ||
	   frame_hit(&next,pixel).hit != {window,{0,0},false,1} { return false }
	// A smaller output and no new allocation. Pan to the last source pixel.
	live[0].pan = {max(u32),max(u32)}
	if !arrange_frames(&next,7,2,{320,240},{0,0,320,240},metrics,live,order) { return false }
	last := frame_hit(&next,{314,234}).hit
	return last == Pointer_Hit{window,{659,343},false,1} && next.views[0].image == image
}
