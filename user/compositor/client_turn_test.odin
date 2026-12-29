#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(test)
correction_ends_only_on_its_own_visible_output :: proc(t: ^testing.T) {
	key := Window_Binding{90,.Application,77}
	small := Client_Offer{key,10,1,protocol.CLIENT_INITIAL}
	large := Client_Offer{key,10,2,protocol.CLIENT_MAX}
	back := Client_Offer{key,10,3,protocol.CLIENT_INITIAL}
	s := Client_Turn{confirmed=small,wanted=small}
	lease: protocol.Frame_Lease
	frame,_ := protocol.begin_frame_write(&lease,10,70)
	testing.expect(t,protocol.submit_frame(&lease,frame) && request_size(&s,large))
	testing.expect(t,take_submission(&s,large,1,&lease,frame,25))
	testing.expect(t,protocol.finish_frame_read(&lease,frame,25) && protocol.collect_frame_release(&lease,frame))
	wrong := protocol.Frame_Id{10,80,7}
	testing.expect(t,arm_submission(&s,frame,wrong) && request_size(&s,back))
	// Nothing to correct while the first answer is still open.
	testing.expect(t,!arm_correction(&s,{10,80,8}) && !settle_correction(&s,wrong,true))
	testing.expect(t,settle_submission(&s,frame,wrong,true,&lease) && s.correction)

	next,_ := protocol.begin_frame_write(&lease,10,70)
	testing.expect(t,protocol.submit_frame(&lease,next))
	held := lease
	first,second := protocol.Frame_Id{10,80,8},protocol.Frame_Id{11,80,9}
	for bad in ([]protocol.Frame_Id{{},{9,80,8},{10,0,8},{10,80,0}}) { testing.expect(t,!arm_correction(&s,bad)) }
	testing.expect(t,!settle_correction(&s,{},true) && !settle_correction(&s,wrong,true))
	testing.expect(t,arm_correction(&s,first) && !arm_correction(&s,second))
	testing.expect(t,!take_submission(&s,back,2,&lease,next,26))
	testing.expect(t,!arm_submission(&s,next,second) && !settle_submission(&s,next,first,true,&lease))
	testing.expect(t,settle_correction(&s,first,false) && s.correction)
	testing.expect(t,!settle_correction(&s,first,true))

	// A replacement renderer draws the retry. The user also changed their
	// mind again. Neither shortens the correction or revives the old offer.
	newest := Client_Offer{key,10,4,{700,400}}
	testing.expect(t,arm_correction(&s,second) && request_size(&s,newest) && !s.withdrawn)
	before := s
	testing.expect(t,!settle_correction(&s,first,true) && !settle_correction(&s,wrong,true) && s == before)
	testing.expect(t,!take_submission(&s,newest,2,&lease,next,26) && lease == held)
	other := Client_Turn{confirmed={{91,.Application,78},10,1,protocol.CLIENT_INITIAL}}
	testing.expect(t,!settle_correction(&other,second,true) && !arm_correction(&other,second))
	testing.expect(t,settle_correction(&s,second,true) && !settle_correction(&s,second,true))
	testing.expect(t,s == Client_Turn{confirmed=small,wanted=newest,last_revision=1})
	testing.expect(t,!take_submission(&s,back,2,&lease,next,26) && !take_submission(&s,newest,1,&lease,next,26))
	testing.expect(t,take_submission(&s,newest,2,&lease,next,26))
}
