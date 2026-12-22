package matcher

import "os:abi"
import "os:drivers"
import rt "os:native"

// Q35 selection diagnostic. The competing declaration is synthetic.
// Only the reviewed pointer build can be launched by this fixture.
@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	start := rt.startup()
	if start.data_len != size_of(abi.PCI_Sample) || start.bundle_size != 0 { rt.exit(abi.DENIED) }
	sample := (cast(^abi.PCI_Sample)&start.data[0])^
	if sample.version != abi.PCI_VIEW_VERSION || sample.observation.lifetime == 0 { rt.exit(abi.DENIED) }
	// Even a correct observation cannot authorize the matcher to attach.
	if rt.invoke(abi.PCI_ACTIVATE, 4, 16384, 8, 1) != abi.DENIED ||
	   rt.invoke(abi.PCI_CHECK_LOCAL_RESET) != abi.DENIED { rt.exit(abi.DENIED) }
	if rt.invoke(abi.SYS_ATTACH, abi.SELF, abi.POINTER_SLOT, 0, int(sample.observation.lifetime)) != abi.DENIED {
		rt.exit(abi.DENIED)
	}
	when #config(MATCH_STALL, false) {
		for { rt.invoke(abi.SYS_SLEEP_TICK) }
	}
	POINTER :: drivers.Build(1)
	OTHER :: drivers.Build(2)
	rules := [1]drivers.Rule{{0, 0x0980, 0, 255}}
	candidates := []drivers.Candidate{{OTHER, rules[:]}, {POINTER, drivers.pointer[:]}}
	policy := drivers.Policy{allowed=[]drivers.Build{POINTER, OTHER}}
	when !#config(MATCH_TIE, false) { policy.default_build = POINTER }
	decision := drivers.choose({sample.observation.id, sample.observation.class_revision}, candidates, policy)
	if decision.build != POINTER { rt.exit(abi.DENIED) }
	when #config(MATCH_WRONG_LIFETIME, false) { rt.exit(int(sample.observation.lifetime)+1) }
	rt.exit(int(sample.observation.lifetime))
}
