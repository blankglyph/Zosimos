#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"
import "os:render"

@(test)
parking_retains_a_scaled_menu_and_grip :: proc(t: ^testing.T) {
	testing.expect(t, probe_placement(42))
	work := protocol.Rect{12,18,300,150}
	live := []Frame_Binding{{4,1,{170,85},0,true,{}}}
	for percent in ([]u16{100,125,150,200}) {
		metrics := Frame_Metrics{3,15,17,25,percent}
		scale :: proc (n, p: u32) -> u32 { return (n*p+99)/100 }
		edge, title := scale(3,u32(percent)), scale(15,u32(percent))
		menu, grip := scale(17,u32(percent)), scale(25,u32(percent))
		for x in ([]i32{min(i32),max(i32)}) {
			scene := Frame_Scene{layout={generation=1}}
			order := []Frame_Position{{4,{x,max(i32)}}}
			testing.expect(t, arrange_frames(&scene,1,0,{320,180},work,metrics,live,order))
			a, m := scene.layout.windows[0].area, scene.views[0].menu
			testing.expect(t, a.width == menu+grip+2*edge && a.height == title+2*edge+1)
			testing.expect(t, a.x >= work.x && a.x+a.width <= 312 && a.y+a.height == 168)
			testing.expect(t, m.width == menu && m.height == title)
			testing.expect(t, frame_hit(&scene,{m.x+m.width-1,m.y+title-1}).menu)
			handle := frame_hit(&scene,{m.x+menu+grip-1,m.y})
			testing.expect(t, handle.hit.frame && !handle.menu && handle.edges == {})
			testing.expect(t, frame_hit(&scene,{a.x,a.y}).edges == {.Top,.Left})
			testing.expect(t, frame_hit(&scene,{a.x+a.width-1,167}).edges == {.Bottom,.Right})
			testing.expect(t, frame_hit(&scene,{a.x,168}) == {})
		}
	}
}

@(test)
render_damage_and_input_agree_on_cropped_pixels :: proc(t: ^testing.T) {
	metrics := Frame_Metrics{1,2,2,2,100}
	image: [12*6]protocol.RGB
	for &p, i in image { p[0] = u8(i+1) }
	work := protocol.Rect{2,1,16,11}
	for origin in ([][2]i32{{-3,1},{12,5},{-9,9},{2,1}}) {
		scene := Frame_Scene{layout={generation=1}}
		order := []Frame_Position{{7,origin}}
		live := []Frame_Binding{{7,4,{12,6},0,true,{}}}
		testing.expect(t, arrange_frames(&scene,1,0,{20,13},work,metrics,live,order))
		v := scene.views[0]
		job := render.Job{version=render.VERSION,count=1,extent={20,13},id={scene=1,revision=1,output={1,2,3}}}
		job.layers[0], job.id.reads[0] = v.content, 5
		dst: [20*13]protocol.RGB
		stack: [len(job.layers)]render.Bound_Layer
		testing.expect(t, render.bind_layers(&job,[]render.Source{{5,{1,3,1},image[:]}},dst[:],&stack))
		for y in 0..<13 { render.compose_row(stack[:1],0,u32(y),dst[20*y:][:20],{}) }
		for pixel, i in dst {
			x, y := u32(i%20), u32(i/20)
			h := frame_hit(&scene,{x,y}).hit
			if h.window == 0 || h.frame { testing.expect(t, pixel == {}); continue }
			testing.expect(t, h.mapping == 4 && h.window == 7)
			testing.expect(t, pixel == image[h.local[1]*12+h.local[0]])
			d, visible := frame_damage(v,{h.local[0],h.local[1],1,1})
			testing.expect(t, visible && d == {x,y,1,1})
		}
		damage, ok := frame_damage(v,{0,0,12,6})
		testing.expect(t, ok && damage == v.content.area)
		_, invalid := frame_damage(v,{max(u32),0,2,1})
		testing.expect(t, !invalid)
		if origin[0] < 0 {
			_, hidden := frame_damage(v,{0,0,1,1})
			testing.expect(t, !hidden)
		}
	}
}

@(test)
frame_order_and_activation_have_separate_lifetimes :: proc(t: ^testing.T) {
	scene := Frame_Scene{layout={generation=2}}
	work := protocol.Rect{0,0,200,100}
	metrics := Frame_Metrics{2,10,10,20,100}
	live := []Frame_Binding{{10,7,{100,50},0,false,{}},{11,9,{100,50},1,false,{}}}
	order := []Frame_Position{{10,{10,10}},{11,{30,10}}}
	testing.expect(t, arrange_frames(&scene,2,0,{200,100},work,metrics,live,order))
	history: Frame_History
	testing.expect(t, remember_frame(&history,&scene,11))
	next := scene
	testing.expect(t, raise_frame(order,10) && !raise_frame(order,12))
	testing.expect(t, arrange_frames(&next,2,1,{200,100},work,metrics,live,order))
	testing.expect(t, frame_hit(&scene,{50,30}).hit.window == 11 && frame_hit(&next,{50,30}).hit.window == 10)
	testing.expect(t, confirmed_frame_hit(&scene,&next,{50,30}) == {})
	testing.expect(t, confirmed_frame_hit(&scene,&next,{15,30}).hit.window == 10)
	testing.expect(t, remember_frame(&history,&next,0) && history.recent[0] == 11)
	testing.expect(t, remember_frame(&history,&next,10) && history.recent[0] == 10 && history.recent[1] == 11)
	testing.expect(t, !remember_frame(&history,&next,12))
	testing.expect(t, arrange_frames(&next,2,2,{200,100},work,metrics,live[1:],order[:1]))
	testing.expect(t, remember_frame(&history,&next,0) && history.recent[0] == 11 && history.recent[1] == 0)
	next.layout.generation += 1
	testing.expect(t, confirmed_frame_hit(&scene,&next,{50,30}) == {})
	testing.expect(t, remember_frame(&history,&next,0) && history.recent == {})
}

@(test)
invalid_or_stale_frame_proposals_leave_the_entire_scene_intact :: proc(t: ^testing.T) {
	scene := Frame_Scene{layout={generation=1}}
	work := protocol.Rect{0,0,320,200}
	m := Frame_Metrics{2,10,10,20,100}
	live := []Frame_Binding{{10,1,{100,50},0,false,{}},{11,2,{100,50},1,false,{}}}
	order := []Frame_Position{{10,{0,0}},{11,{90,10}}}
	testing.expect(t, arrange_frames(&scene,1,0,{320,200},work,m,live,order))
	saved := scene
	order[0].origin = {-200,50}
	testing.expect(t, !arrange_frames(&scene,1,0,{320,200},work,m,live,order))
	testing.expect(t, !arrange_frames(&scene,2,1,{320,200},work,m,live,order))
	testing.expect(t, !arrange_frames(&scene,1,1,{320,200},{0,0,33,200},m,live,order))
	testing.expect(t, !arrange_frames(&scene,1,1,{320,200},{max(u32),1,100,70},m,live,order))
	testing.expect(t, !arrange_frames(&scene,1,1,{320,200},work,m,live,order[:1]))
	for bad in ([]Window_Id{10,12,0}) {
		order[1].window = bad
		testing.expect(t, !arrange_frames(&scene,1,1,{320,200},work,m,live,order))
	}
	order[1].window = 11
	for size in ([]protocol.Extent{{0,10},{1,0},{65536,20},{65535,max(u32)},{max(u32),max(u32)}}) {
		live[1].image = size
		testing.expect(t, !arrange_frames(&scene,1,1,{320,200},work,m,live,order))
	}
	testing.expect(t, scene == saved)
}

@(test)
an_untrusted_origin_cannot_hide_controls_or_redirect_a_pending_press :: proc(t: ^testing.T) {
	scene := Frame_Scene{layout={generation=4}}
	m := Frame_Metrics{2,10,10,20,100}
	live := []Frame_Binding{{8,1,{70,40},0,false,{}}}
	order := []Frame_Position{{8,{min(i32),max(i32)}}}
	work := protocol.Rect{15,5,100,80}
	testing.expect(t, arrange_frames(&scene,4,0,{120,90},work,m,live,order))
	testing.expect(t, scene.layout.windows[0].area == {15,31,74,54})
	next := scene
	live[0].mapping += 1
	testing.expect(t, arrange_frames(&next,4,1,{120,90},work,m,live,order))
	testing.expect(t, confirmed_frame_hit(&scene,&next,{19,47}) == {})
	testing.expect(t, confirmed_frame_hit(&scene,&next,{19,36}).menu)
	order[0].origin = {16,31}
	testing.expect(t, arrange_frames(&next,4,2,{120,90},work,m,live,order))
	testing.expect(t, confirmed_frame_hit(&scene,&next,{19,36}) == {})
	// A small retained image gets trusted padding at a larger control scale.
	live[0].image = {1,1}
	m.percent = 200
	testing.expect(t, arrange_frames(&next,4,3,{120,90},work,m,live,order))
	testing.expect(t, frame_hit(&next,{20,55}).hit == Pointer_Hit{8,{0,0},false,2})
	testing.expect(t, frame_hit(&next,{21,55}).hit.frame)
}
