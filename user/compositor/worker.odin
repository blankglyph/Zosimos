#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import "os:render"
import rt "os:native"

when abi.OFFLINE_KIT {
	// No client, keyboard, device, control or PRESENT grants. The worker
	// can only read this job, fill the authorized hidden output and reply.
	render_worker :: proc "contextless" () -> ! {
		lease, stage := rt.handle("lifetime"),rt.handle("pixels-wide")
		pages,pixels := protocol.scene_span(stage > 0)
		if stage <= 0 { stage = rt.handle("pixels") }
		addr := rt.invoke(abi.BUFFER_SELF,protocol.FINAL_PAGES)
		require(lease > 0 && stage > 0 && addr > 0 && rt.handle("screen") < 0 && rt.startup().display == {})
		output := (cast(^[protocol.FINAL_PIXELS]protocol.RGB)uintptr(addr))[:]
		prior: protocol.Frame_Id
		for {
			ev,rc := rt.wait_events([]int{abi.SELF,lease,stage})
			if rc != 0 || rt.is_closed(&ev,lease) || rt.is_closed(&ev,stage) { rt.exit(0) }
			m,n := rt.receive_offers(poll=true)
			if m == nil { continue }
			job,ok := render.decode(m)
			id := job.id.output
			if !ok || n != 0 || job.id.scene != id.generation || job.id.revision != id.sequence ||
			   prior != {} && (id.generation != prior.generation || id.sequence <= prior.sequence) { rt.exit(1) }
			read := rt.invoke(abi.BUFFER_READ,pages)
			if read <= 0 { rt.exit(1) }
			src := (cast([^]protocol.RGB)uintptr(read))[:pixels]
			source := render.Source{job.id.reads[0],{id.generation,1,id.sequence},src}
			layers: [len(job.layers)]render.Bound_Layer
			if !render.bind_layers(&job,[]render.Source{source},output,&layers) { rt.exit(1) }
			w,h := job.extent[0],job.extent[1]
			for y in 0..<h {
				// Only this floating desktop uses the worker. Shade the
				// exposed strip in the existing background pass.
				bg := BACKGROUND
				if h >= TASK_BAR_HEIGHT && y >= h-TASK_BAR_HEIGHT {
					bg = taskbar_row(int(y-(h-TASK_BAR_HEIGHT)))
				}
				render.compose_row(layers[:job.count],0,y,output[y*w:][:w],bg)
			}
			m^ = {op=protocol.STAGE_PIXELS,length=size_of(id)}
			copy(m.bytes[:],(cast(^[size_of(id)]u8)&id)[:])
			if rt.invoke(abi.SYS_CALL,stage,0,abi.REPLY_VALUE,abi.CALL_BUFFER) != 0 { rt.exit(1) }
			prior = id
			render.complete(m,job.id)
			rt.reply(0)
		}
	}
}
