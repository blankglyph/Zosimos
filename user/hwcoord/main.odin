package hwcoord

import "os:abi"
import "os:drivers"
import rt "os:native"

// Diagnostic coordinator. A fresh process can assess existing services
// without owning their grants or receiving task controls.
@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	when abi.OFFLINE_KIT { paired() }
	if rt.startup().bundle_size != 0 || rt.startup().data_len != size_of(u64) { rt.exit(1) }
	session := (cast(^u64)&rt.startup().data[0])^
	if session == 0 || rt.invoke(abi.PCI_GRANT_STATE, 0, abi.POINTER_SLOT, 1) != abi.DENIED ||
	   rt.invoke(abi.SYS_ATTACH, abi.SELF, abi.POINTER_SLOT, 0, 1) != abi.DENIED { rt.exit(1) }
	serial: u64
	for {
		m, count := rt.receive_offers()
		if count != 0 || m.op != drivers.REVIEW || m.length != size_of(drivers.Review) {
			rt.reply(abi.INVALID)
			continue
		}
		r := (cast(^drivers.Review)&m.bytes[0])^
		if r.session != session || r.serial <= serial {
			rt.reply(abi.DENIED)
			continue
		}
		serial = r.serial
		rt.reply(int(drivers.reconcile(r)))
	}
}

// The normal coordinator is isolated from the archive, device mappings,
// task controls and application endpoints. Reconstruct only confirmed
// grants on replacement. No operation reassigns an existing device.
paired :: proc "contextless" () -> ! {
	start := rt.startup()
	if start.bundle_size != 0 || start.data_len != size_of(drivers.Paired_View) { rt.exit(abi.DENIED) }
	v := cast(^drivers.Paired_View)&start.data[0]
	if v.version != drivers.PAIRED_POLICY || v.session == 0 { rt.exit(abi.DENIED) }
	choice := drivers.select_boot(v)
	for state, i in v.grants {
		if state != .Active { continue }
		// Refuse a replacement session with unexpected authority. Even a
		// confirmed live name confers no claim or reset rights here.
		slot, id := drivers.PAIRED_ROLES[i], int(v.devices[i].lifetime)
		if choice.devices[i] != v.devices[i].lifetime ||
		   rt.invoke(abi.PCI_GRANT_STATE, 0, slot, id) != abi.DENIED ||
		   rt.invoke(abi.SYS_ATTACH, abi.SELF, slot, 0, id) != abi.DENIED ||
		   rt.invoke(abi.PCI_CHECK_LOCAL_RESET, slot) != abi.INVALID ||
		   rt.invoke(abi.PCI_CHECK_LOCAL_RESET) != abi.DENIED { rt.exit(abi.DENIED) }
	}
	sent := false
	for {
		m, count := rt.receive_offers()
		if count != 0 || m.op != drivers.SELECT_BOOT || m.length != 0 || sent {
			rt.reply(abi.DENIED)
			continue
		}
		sent = true
		m.length = size_of(choice)
		(cast(^drivers.Selection)&m.bytes[0])^ = choice
		rt.reply(0)
	}
}
