package hwcoord

import "os:abi"
import "os:drivers"
import rt "os:native"

// Diagnostic coordinator. A fresh process can assess existing services
// without owning their grants or receiving task controls.
@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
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
