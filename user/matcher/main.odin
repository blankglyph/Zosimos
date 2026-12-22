package matcher

import "os:abi"
import "os:drivers"
import rt "os:native"

// Q35 selection diagnostic. The competing declaration is synthetic.
// Only the reviewed pointer build can be launched by this fixture.
@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	start := rt.startup()
	if start.data_len != size_of(abi.PCI_Sample) || start.bundle_size != 0 { rt.exit(1) }
	sample := (cast(^abi.PCI_Sample)&start.data[0])^
	if sample.version != abi.PCI_SAMPLE_VERSION { rt.exit(1) }
	when #config(MATCH_STALL, false) {
		for { rt.invoke(abi.SYS_SLEEP_TICK) }
	}
	POINTER :: drivers.Build(1)
	OTHER :: drivers.Build(2)
	rules := [1]drivers.Rule{{0, 0x0980, 0, 255}}
	candidates := []drivers.Candidate{{OTHER, rules[:]}, {POINTER, drivers.pointer[:]}}
	policy := drivers.Policy{allowed=[]drivers.Build{POINTER, OTHER}}
	when !#config(MATCH_TIE, false) { policy.default_build = POINTER }
	decision := drivers.choose({sample.id, sample.class_revision}, candidates, policy)
	if decision.build != POINTER { rt.exit(1) }
	rt.exit(0)
}
