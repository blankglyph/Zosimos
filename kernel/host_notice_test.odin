#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
host_change_outlives_the_reader_but_its_acknowledgement_does_not :: proc(t: ^testing.T) {
	l: Notice_Link
	normal, parked, replacement: Task
	testing.expect_value(t,grant_notice(&l,&normal,2,abi.HOST_READER),abi.NOT_FOUND)
	l.present = true
	testing.expect_value(t,grant_notice(&l,&parked,2,abi.HOST_RETRY),0)
	testing.expect(t,!owns_notice(&l,&parked,abi.HOST_RETRY))
	testing.expect_value(t,grant_notice(&l,&normal,2,abi.HOST_READER),0)
	testing.expect_value(t,take_notice_owner(&l,&parked,abi.HOST_RETRY),abi.BUSY)
	testing.expect(t,owns_notice(&l,&normal,abi.HOST_READER))
	l.pending, l.byte = true, 0xa5
	testing.expect(t,!matching_answer(&l,0xa5))
	l.read = true
	testing.expect(t,matching_answer(&l,0xa5) && !matching_answer(&l,0x1a5))
	testing.expect(t,!matching_answer(&l,0xa6))
	l.byte = 0x84
	for i in 0..<256 {
		testing.expect(t,matching_answer(&l,u64(i)) == (i == 0x84 || i == 0xa4 || i == 0xc4))
	}
	l.byte = 0xa5
	drop_notice_owner(&l,&parked)
	testing.expect(t,matching_answer(&l,0xa5))
	drop_notice_owner(&l,&normal)
	testing.expect(t,l.pending && !matching_answer(&l,0xa5))
	testing.expect_value(t,take_notice_owner(&l,&parked,abi.HOST_RETRY),0)
	testing.expect(t,!owns_notice(&l,&normal,abi.HOST_READER) && !matching_answer(&l,0xa5))
	testing.expect_value(t,grant_notice(&l,&replacement,2,abi.HOST_READER),abi.BUSY)
	testing.expect(t,replacement.caps[2].kind == .Empty && owns_notice(&l,&parked,abi.HOST_RETRY))
	l.read = true
	testing.expect(t,matching_answer(&l,0xa5))
	drop_notice_owner(&l,&parked)
	testing.expect_value(t,grant_notice(&l,&replacement,2,abi.HOST_READER),0)
	testing.expect(t,!matching_answer(&l,0xa5) && !owns_notice(&l,&parked,abi.HOST_RETRY))
	l.read, l.failed = true,true
	testing.expect(t,!matching_answer(&l,0xa5))
}

@(test)
capture_must_not_cross_notice_owners :: proc(t: ^testing.T) {
	for request in ([3]u8{abi.HOST_ARM,abi.HOST_CHECK,abi.HOST_CHECK_NEXT}) {
		owner, spare, replacement: Task
		l := Notice_Link{present=true, pending=true, byte=request}
		testing.expect_value(t,take_notice_owner(&l,&owner,abi.HOST_READER),0)
		l.read = true
		grant := u64(request) | abi.HOST_ALLOW
		for i in 0..<256 {
			testing.expect(t,matching_answer(&l,u64(i)) == (i == int(request) || i == int(grant)))
		}
		testing.expect(t,notice_reply(&l,grant) == u8(grant) && grant != 0xf4)
		drop_notice_owner(&l,&owner)
		testing.expect_value(t,take_notice_owner(&l,&spare,abi.HOST_RETRY),0)
		l.read = true
		testing.expect(t,matching_answer(&l,u64(request)) && !matching_answer(&l,grant))
		drop_notice_owner(&l,&spare)
		testing.expect_value(t,take_notice_owner(&l,&replacement,abi.HOST_READER),0)
		l.read = true
		testing.expect(t,matching_answer(&l,grant) && notice_reply(&l,grant) == request)
	}
}
