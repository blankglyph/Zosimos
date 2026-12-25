package init

import "os:abi"
import "os:protocol"
import rt "os:native"

// A VM launcher protects a disk it does not recognize. Only it can end that or
// keep the disk for later starts, so init asks about one exact drive and believes
// nothing but a matching answer. The
// reply line is separate from everything a program or an outside person can use.
// The token tells an answer to this question from a late one to an earlier one.
Unlock :: struct {
	asked: bool,
	token, place: u32,
	seen: [ANSWER]u8, // the latest bytes, oldest first
}
ANSWER :: 6 // 0xd1, four bytes of token, result

// Returns zero until the last ANSWER bytes are a whole answer to this question.
answer_byte :: proc "contextless" (u: ^Unlock, code: u8) -> int {
	for i in 1..<ANSWER { u.seen[i-1] = u.seen[i] }
	u.seen[ANSWER-1] = code
	if u.seen[0] != u8(abi.Boot_Stage.Release_Answer) { return 0 }
	for i in 0..<uint(4) { if u.seen[1+i] != u8(u.token>>(8*i)) { return 0 } }
	switch code {
	case 1: return 1
	case 2: return protocol.DISK_MOVED
	case 3: return protocol.DISK_PROTECTED
	case 5..=u8(max(protocol.Keep_State)): return int(code)
	}
	return protocol.DISK_UNCERTAIN
}

// Ask once, then look for the answer without waiting. Zero means the launcher
// has done it. WOULD_BLOCK means it has not said anything yet. Without a step to
// keep the drive this asks to make it writable, and no Keep_State is an answer.
ask_launcher :: proc "contextless" (u: ^Unlock, slot: int, place: u32, step := protocol.Choice_Step.Release) -> int {
	when abi.OFFLINE_KIT {
		if !u.asked {
			u^ = {asked=true, token=u32(rt.monotonic_ns())|1, place=place}
			stage, target := abi.Boot_Stage.Release_Disk, slot
			if step >= .Ask { stage, target = .Keep_Disk, slot|(int(step)-int(protocol.Choice_Step.Ask)+1)<<8 }
			rc := rt.invoke(abi.BOOT_STATUS, abi.FACTORY, int(stage), target, int(u64(place)<<32|u64(u.token)))
			if rc != 0 { return protocol.DISK_PROTECTED }
		}
		for _ in 0..<4*ANSWER {
			code := rt.invoke(abi.BOOT_STATUS, abi.FACTORY, int(abi.Boot_Stage.Release_Answer))
			if code < 0 { return code if code == abi.WOULD_BLOCK else protocol.DISK_PROTECTED }
			switch rc := answer_byte(u, u8(code)); {
			case rc == 0:
			case rc == 1: return 0
			case rc < 0 || step >= .Ask: return rc
			case: return protocol.DISK_UNCERTAIN
			}
		}
		return abi.WOULD_BLOCK
	} else {
		return protocol.DISK_PROTECTED // Other builds have no agreed launcher.
	}
}
