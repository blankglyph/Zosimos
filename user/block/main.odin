package block

import "base:intrinsics"
import "os:abi"
import "os:drivers"
import rt "os:native"
import fs "os:storage"
import "os:store"

// Each trusted process owns one controller and issues one command at a time.
// It serves up to three volumes. Each has its own exchange page and method, so
// their providers share nothing. DMA only uses private pinned pages.
info := cast(^abi.Device_Info)uintptr(abi.DEVICE_INFO)
io := uintptr(abi.DEVICE_BASE)
dma := uintptr(abi.DEVICE_DMA)
transfer_pages := cast(^[fs.VOLUMES]store.Page)uintptr(abi.EXCHANGE)
data := cast(^store.Page)uintptr(abi.DEVICE_DMA+7*4096)

get :: proc "contextless" (a: uintptr, $T: typeid) -> T {
	return intrinsics.volatile_load(cast(^T)a)
}
put :: proc "contextless" (a: uintptr, v: $T) {
	intrinsics.volatile_store(cast(^T)a, v)
}
fence :: proc "contextless" () { intrinsics.atomic_thread_fence(.Seq_Cst) }
wait_reg :: proc "contextless" (addr: uintptr, mask, want: u32) -> bool {
	for spin in 0..<20000000 {
		if spin%100000 == 99999 { pause() }
		if get(addr, u32)&mask == want { return true }
	}
	return false
}
@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	start := rt.startup()
	if start.data_len != size_of(fs.Block_Grant) { rt.exit(1) }
	grant := (cast(^fs.Block_Grant)&start.data[0])^
	lifetime := (cast(^abi.PCI_Lifetime)uintptr(abi.DEVICE_INFO+abi.PCI_LIFETIME_OFFSET))^
	if !valid_grant(grant, lifetime) || !drivers.accepts(info, drivers.block[:]) { rt.exit(1) }
	irq = drivers.activate(info)
	if irq < 0 { rt.exit(1) }
	// Settle which drives these are before reading or writing their contents.
	answered := false
	switch info.config[0] {
	case 0x10421af4:
		if sectors := virtio_start(); sectors > 0 {
			virtio_identity()
			unit := Unit{sectors=sectors, per_block=8, transport=1}
			match_drive(volumes[:], grant.volumes[:], reported, unit)
			offer_drive(reported, unit)
			answered = true
		}
	case 0x29228086: answered = sata_start(&grant)
	case 0x00101b36: answered = nvme_start(&grant)
	}
	if !answered { rt.exit(1) }
	refuse_overlaps(volumes[:], grant.volumes[:])
	report := fs.Drive_Report{answered=fs.DRIVES_ANSWERED}
	for &v, i in volumes {
		bit := u8(1)<<uint(i)
		expected := grant.volumes[i]
		if v.state == .Found {
			current = v.unit
			bound: bool
			v.window, bound = bind_window(expected.region, v.unit.sectors, v.unit.per_block, info.config[0] == 0x29228086)
			v.state = .Held if bound && check_layout(expected.layout, expected.region, v.unit.per_block, read_block) else .Refused
		}
		switch v.state {
		case .Held: report.held |= bit
		case .Refused: report.refused |= bit
		case .Shared: report.shared |= bit
		case .Absent, .Found:
		}
	}
	// Stay for a drive that a person could still choose. The kernel keeps a
	// controller out of use for the rest of the boot once its driver exits.
	if report.held == 0 && offered == 0 { rt.exit(int(transmute(u32)report)) }
	resets := 0
	checked: u64 // the one drive that still was what a person saw
	for {
		m := rt.receive()
		if m.op == drivers.BLOCK_READY && m.length == 0 {
			(cast(^fs.Drive_Report)&m.bytes[0])^ = report
			m.length = size_of(report)
			rt.reply(0)
			continue
		}
		if m.op == fs.BLOCK_SURVEY && m.length == 2 {
			n, i := int(m.bytes[0]), int(m.bytes[1])
			s: fs.Drive_Survey
			survey_drive(n, i, grant.volumes[:], &s)
			(cast(^fs.Drive_Survey)&m.bytes[0])^ = s
			m.length = size_of(s)
			rt.reply(0)
			continue
		}
		if k := m.op-fs.BLOCK_CHECK; m.op >= fs.BLOCK_CHECK && k < fs.OFFERS*fs.VOLUMES && m.length == size_of(u64) {
			seal := (cast(^u64)&m.bytes[0])^
			if checked != 0 && rt.set_ready(checked, false) != 0 { rt.exit(2) }
			place, rc := check_drive(int(k)/fs.VOLUMES, int(k)%fs.VOLUMES, grant.volumes[:], seal)
			checked = fs.block_checked(k, place) if rc == 0 else 0
			if checked != 0 && rt.set_ready(checked, true) != 0 { rt.exit(2) }
			m.length = 0
			rt.reply(rc)
			continue
		}
		if k := m.op-fs.BLOCK_ADMIT; m.op >= fs.BLOCK_ADMIT && k < fs.OFFERS*fs.VOLUMES && m.length == size_of(u64) {
			seal := (cast(^u64)&m.bytes[0])^
			rc := admit_drive(int(k)/fs.VOLUMES, int(k)%fs.VOLUMES, grant.volumes[:], seal)
			if rc == 0 { report.held |= u8(1)<<uint(k%fs.VOLUMES) }
			// Only the latest answer for a volume counts. It withdraws the others.
			for drive in 0..<u64(fs.OFFERS) {
				op := fs.BLOCK_ADMIT+drive*fs.VOLUMES+k%fs.VOLUMES
				if rt.set_ready(op, rc == 0 && op == m.op) != 0 { rt.exit(2) }
			}
			m.length = 0
			rt.reply(rc)
			continue
		}
		i := m.op-fs.BLOCK
		if m.op < fs.BLOCK || i >= fs.VOLUMES || volumes[i].state != .Held || m.length != size_of(fs.Block_Request) {
			rt.reply(abi.INVALID)
			continue
		}
		v := &volumes[i]
		v.serving = true
		r := (cast(^fs.Block_Request)&m.bytes[0])^
		if (r.op == 3 || r.op == 4) && r.index != 0 {
			rt.reply(abi.INVALID)
			continue
		}
		if r.op == 3 {
			// Exclusive peer reconnect after a provider restart.
			rt.set_ready(fs.BLOCK+i, false)
			v.done = false
			(cast(^fs.Block_Info)&m.bytes[0])^ = {v.window.region.rights, v.unit.transport, v.last}
			rt.reply(int(v.window.region.blocks))
			continue
		}
		if r.op == 4 {
			if !v.done || r.id != v.last {
				rt.reply(abi.INVALID)
				continue
			}
			rt.set_ready(fs.BLOCK+i, false)
			v.done = false
			rt.reply(v.completion)
			continue
		}
		if v.done {
			rt.reply(abi.BUSY)
			continue
		}
		command, allowed := plan_command(v.window, r, v.last)
		if !allowed {
			rt.reply(abi.INVALID)
			continue
		}
		v.last = r.id
		op := command.op
		if op == .Write { data^=transfer_pages[i] }
		// Release the caller before touching the queue. Its exchange page
		// bounds it to one uncollected command.
		rt.reply(0)
		current = v.unit
		success := false
		switch v.unit.transport {
		case 1:
			result := virtio_transfer(command, v.unit.sectors, &resets, virtio, virtio_start)
			// Never advertise readiness or receive a reconnect while a
			// device could still be using the command or its buffers.
			if result == .Unresolved { rt.exit(2) }
			success = result == .Success
		case 5: success = nvme(command)
		case: success = sata(command)
		}
		if !success && v.unit.transport != 1 {
			// Another drive may continue only if this one has let go of the
			// shared data page. Its own volumes stay offline until reboot.
			if !(settled if v.unit.transport == 5 else stop_port()) { rt.exit(2) }
			report.held = 0
			for &other, j in volumes {
				if other.state == .Held && other.unit.child == v.unit.child {
					other.state = .Refused
					if rt.revoke(fs.BLOCK+u64(j)) != 0 { rt.exit(2) }
				}
				if other.state == .Held { report.held |= 1<<uint(j) }
			}
			if report.held == 0 { rt.exit(2) }
			continue
		}
		v.completion = 0 if success else fs.IO
		if success && op == .Read { transfer_pages[i] = data^ }
		v.done = true
		if rt.set_ready(fs.BLOCK+i, true) != 0 { rt.exit(2) }
	}
}

// Give the host time to complete durable flushes. Bound each poll by 200
// scheduler ticks in addition to a fixed amount of spinning.
pause :: proc "contextless" () { rt.invoke(abi.SYS_SLEEP_TICK) }

irq: int
reported: fs.Drive_Identity // the last drive to answer
volumes: [fs.VOLUMES]Volume
current: Unit // the drive that receives the next command
unsettled: bool // a Virtio command may still be using its pages

// Startup and survey only. The range checks do not apply yet and nothing is written.
read_block :: proc "contextless" (block: u64) -> ^store.Page {
	lba, ok := sector_address(block, current.per_block)
	if !ok { return nil }
	command := Command{.Read, lba, current.per_block}
	switch info.config[0] {
	case 0x10421af4:
		result := virtio(command)
		ok = result == .Success
		if result == .Unresolved { unsettled = true }
	case 0x29228086: ok = sata(command)
	case 0x00101b36: ok = nvme(command)
	}
	return data if ok else nil
}
wait_device :: proc "contextless" () {
	if irq > 0 && rt.ready(rt.wait_any([]int{irq}, 10), irq) {
		rt.invoke(abi.SYS_DEVICE_IRQ, irq)
	}
}
