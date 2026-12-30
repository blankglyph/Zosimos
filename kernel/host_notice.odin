package kernel

import "os:abi"

// Only the paired launcher attaches this device. One outstanding
// notification, held across owner loss until consumed and answered.
Notice_Link :: struct {
	owner: ^Task,
	role: u64,
	byte: u8,
	present, pending, read, failed, stale: bool,
}

owns_notice :: proc "contextless" (link: ^Notice_Link, task: ^Task, role: u64) -> bool {
	return link.present && task != nil && task == link.owner && role == link.role
}

take_notice_owner :: proc "contextless" (link: ^Notice_Link, task: ^Task, role: u64) -> int {
	if !link.present { return abi.NOT_FOUND }
	if link.owner != nil || task == nil { return abi.BUSY }
	link.owner, link.role, link.read = task, role, false
	return 0
}

drop_notice_owner :: proc "contextless" (link: ^Notice_Link, task: ^Task) {
	if link.owner != task { return }
	if link.pending { link.stale = true }
	link.owner,link.role,link.read = nil,0,false
}

grant_notice :: proc "contextless" (link: ^Notice_Link, child: ^Task, slot, role: u64) -> int {
	if !link.present { return abi.NOT_FOUND }
	if role == abi.HOST_READER {
		if rc := take_notice_owner(link,child,role); rc != 0 { return rc }
	} else if role != abi.HOST_RETRY { return abi.DENIED }
	child.caps[slot] = {kind=.Host_Notice,op=role}
	return 0
}

matching_answer :: proc "contextless" (link: ^Notice_Link, value: u64) -> bool {
	if link.owner == nil || !link.pending || !link.read || link.failed { return false }
	want := u64(link.byte)
	if value == want { return true }
	if abi.capture_notice(int(want)) {
		return link.role == abi.HOST_READER && value == (want | abi.HOST_ALLOW)
	}
	// A capacity probe can report busy or unavailable. Preserve its
	// sequence and source. Never accept a changed cancellation byte.
	return want&0xe3 == 0x80 && (value == want+0x20 || value == want+0x40)
}

notice_reply :: proc "contextless" (link: ^Notice_Link, value: u64) -> u8 {
	// A replacement must finish the outstanding exchange, but it
	// cannot authorize a grab requested from an earlier owner.
	if link.stale && abi.capture_notice(int(link.byte)) { return link.byte }
	return u8(value)
}

when abi.OFFLINE_KIT {
	NOTICE_PORT :: 0x2f8
	notices: Notice_Link

	notice_setup :: proc "contextless" () {
		if port_in(NOTICE_PORT+5) == 0xff { return }
		old := port_in(NOTICE_PORT+7)
		defer port_out(NOTICE_PORT+7,old)
		for value in ([2]u8{0x55,0xaa}) {
			port_out(NOTICE_PORT+7,value)
			if port_in(NOTICE_PORT+7) != value { return }
		}
		port_out(NOTICE_PORT+3,0x80)
		port_out(NOTICE_PORT,1)
		port_out(NOTICE_PORT+1,0)
		port_out(NOTICE_PORT+3,3)
		port_out(NOTICE_PORT+2,7)
		port_out(NOTICE_PORT+4,0x0b)
		notices.present = true
		port_out(NOTICE_PORT+1,1)
		mask_pic_line(.Host_Notice, false)
		// OVMF also writes boot text here. End it with a distinct
		// version marker that cannot be a cancellation acknowledgement.
		port_out(NOTICE_PORT,0xf4)
	}

	notice_irq :: proc "contextless" () {
		if !notices.present || notices.failed { return }
		line := port_in(NOTICE_PORT+5)
		if line & 0x1e != 0 || line & 1 != 0 && notices.pending {
			notices.failed,notices.pending = true,true
			mask_pic_line(.Host_Notice, true)
		} else if line & 1 != 0 {
			notices.byte = port_in(NOTICE_PORT)
			notices.stale = notices.owner == nil
			notices.pending,notices.read = true,false
		}
	}

	read_notice :: proc "contextless" () -> int {
		if notices.failed { return abi.CLOSED }
		if !notices.pending { return abi.WOULD_BLOCK }
		notices.read = true
		return int(notices.byte)
	}

	answer_notice :: proc "contextless" (value: u64) -> int {
		if !matching_answer(&notices,value) { return abi.DENIED }
		if port_in(NOTICE_PORT+5)&0x20 == 0 { return abi.WOULD_BLOCK }
		port_out(NOTICE_PORT,notice_reply(&notices,value))
		notices.pending,notices.read = false,false
		return 0
	}

	retry_route :: proc "contextless" (task: ^Task, factory: Cap, control, enable, version: u64) -> int {
		if task != &tasks[0] || factory.kind != .Factory { return abi.DENIED }
		if enable > 1 || version != abi.HOST_VERSION { return abi.INVALID }
		if !notices.present { return abi.NOT_FOUND }
		child := lookup(task, control)
		if child.kind != .Control || child.target == nil || child.target.state == .Exited { return abi.DENIED }
		if enable == 0 {
			if !owns_notice(&notices,child.target,abi.HOST_RETRY) { return abi.DENIED }
			drop_notice_owner(&notices,child.target)
			return 0
		}
		for slot in ([2]int{abi.KEYBOARD_SLOT,abi.SPARE_KEYBOARD}) {
			m := &pci_claim.slots[slot]
			if m.driver != child.target || m.quarantined || m.function == nil { continue }
			if pci_grant_state(&pci_inventory,&pci_claim,&devices,task,child.target,u64(slot),
			                   m.function.lifetime,pci_read) != int(abi.PCI_Grant_State.Active) { return abi.DENIED }
			for cap in child.target.caps {
				if cap.kind == .Host_Notice && cap.op == abi.HOST_RETRY {
					return take_notice_owner(&notices,child.target,abi.HOST_RETRY)
				}
			}
		}
		return abi.DENIED
	}
}
