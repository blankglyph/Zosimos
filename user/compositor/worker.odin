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
		prior: Previous_Image
		for {
			ev,rc := rt.wait_events([]int{abi.SELF,lease,stage})
			if rc != 0 || rt.is_closed(&ev,lease) || rt.is_closed(&ev,stage) { rt.exit(0) }
			m,n := rt.receive_offers(poll=true)
			if m == nil { continue }
			job,ok := render.decode(m)
			id := job.id.output
			if !ok || n != 0 || job.id.scene != id.generation || job.id.revision != id.sequence ||
			   prior.id != {} && (id.generation != prior.id.generation || id.sequence <= prior.id.sequence) { rt.exit(1) }
			read := rt.invoke(abi.BUFFER_READ,pages)
			if read <= 0 { rt.exit(1) }
			src := (cast([^]protocol.RGB)uintptr(read))[:pixels]
			source := render.Source{job.id.reads[0],{id.generation,1,id.sequence},src}
			layers: [len(job.layers)]render.Bound_Layer
			if !render.bind_layers(&job,[]render.Source{source},output,&layers) { rt.exit(1) }
			request := compose_image(&prior,id,job.extent,layers[:job.count],output,BACKGROUND)
			m^ = {op=protocol.STAGE_PIXELS,length=size_of(request)}
			copy(m.bytes[:],(cast(^[size_of(request)]u8)&request)[:])
			if rt.invoke(abi.SYS_CALL,stage,0,abi.REPLY_VALUE,abi.CALL_BUFFER) != 0 { rt.exit(1) }
			render.complete(m,job.id)
			rt.reply(0)
		}
	}
}
