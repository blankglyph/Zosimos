#+build !freestanding
package drivers

import "core:testing"
import "os:abi"

tablet := Device{abi.VIRTIO_INPUT, 0x09800003}

@(test)
authorized_preference_then_default_then_unique :: proc(t: ^testing.T) {
	generic := [1]Rule{{0, 0x0980, 0, 255}}
	builds := [3]Candidate{{1, pointer[:]}, {2, generic[:]}, {3, keyboard[:]}}
	policy := Policy{allowed=[]Build{1, 2, 3}, preferred=2, default_build=1}
	for i in 0..<3 {
		for j in 0..<3 {
			if i == j { continue }
			order := []Candidate{builds[i], builds[j], builds[3-i-j]}
			p := policy
			testing.expect(t, choose(tablet, order, p) == Decision{2, .Preferred})
			p.preferred = 3 // An approved keyboard build is still incompatible.
			testing.expect(t, choose(tablet, order, p) == Decision{1, .Default})
			p.default_build = 0
			testing.expect(t, choose(tablet, order, p) == Decision{0, .Ambiguous})
			p.allowed = []Build{1, 3}
			p.preferred, p.default_build = 2, 2
			testing.expect(t, choose(tablet, order, p) == Decision{1, .Only})
		}
	}
}

@(test)
matching_never_grants_authority :: proc(t: ^testing.T) {
	builds := []Candidate{{1, pointer[:]}, {2, keyboard[:]}}
	denied := Policy{preferred=1, default_build=1}
	testing.expect(t, choose(tablet, builds, denied) == Decision{0, .Not_Approved})
	testing.expect(t, choose(tablet, nil, denied) == Decision{0, .No_Match})
	denied.allowed = []Build{2}
	testing.expect(t, choose(tablet, builds, denied) == Decision{0, .No_Match})
	// An unrelated unapproved entry cannot break a reviewed default.
	builds[1].rules = nil
	testing.expect(t, choose(tablet, builds, Policy{allowed=[]Build{1}}) == Decision{1, .Only})
}

@(test)
whole_declarations_and_revision_bounds :: proc(t: ^testing.T) {
	rules := []Rule{{0, 0x0980, 3, 5}, {abi.VIRTIO_INPUT, 0x0980, 3, 3}}
	candidates := []Candidate{{4, rules}}
	policy := Policy{allowed=[]Build{4}}
	for rev: u32 = 2; rev <= 6; rev += 1 {
		d := Device{tablet.id, 0x09800000 | rev}
		want := Decision{0, .No_Match}
		if rev >= 3 && rev <= 5 { want = {4, .Only} }
		testing.expect(t, choose(d, candidates, policy) == want)
	}
	for bad in ([]Rule{{0, 0, 0, 255}, {0, 0xffff, 0, 255}, {0, 0x0980, 4, 3},
	                   {0xffffffff, 0x0980, 0, 255}, {0xffff0001, 0x0980, 0, 255}}) {
		rules[1] = bad
		testing.expect(t, choose(tablet, candidates, policy) == Decision{0, .Invalid})
	}
	candidates[0].rules = nil
	testing.expect(t, choose(tablet, candidates, policy) == Decision{0, .Invalid})
}

@(test)
reject_invalid_keys_and_unavailable_devices :: proc(t: ^testing.T) {
	policy := Policy{allowed=[]Build{1}, preferred=1}
	candidates := []Candidate{{1, pointer[:]}, {1, keyboard[:]}}
	testing.expect(t, choose(tablet, candidates, policy) == Decision{0, .Invalid})
	candidates[1].build = 0
	testing.expect(t, choose(tablet, candidates, policy) == Decision{0, .Invalid})
	for id in ([]u32{0, 0xffffffff, 0xffff0001}) {
		testing.expect(t, choose({id, tablet.class_revision}, candidates[:1], policy) == Decision{0, .Invalid})
	}
}

@(test)
capacity_never_selects_from_a_prefix :: proc(t: ^testing.T) {
	builds: [MAX_BUILDS+1]Candidate
	allowed: [MAX_BUILDS+1]Build
	rules: [MAX_RULES+1]Rule
	for &rule in rules { rule = pointer[1] }
	for &candidate, i in builds {
		allowed[i] = Build(i+1)
		candidate = {allowed[i], rules[:MAX_RULES]}
	}
	policy := Policy{allowed=allowed[:MAX_BUILDS], preferred=1}
	testing.expect(t, choose(tablet, builds[:MAX_BUILDS], policy) == Decision{1, .Preferred})
	testing.expect(t, choose(tablet, builds[:], policy) == Decision{0, .Limit})
	builds[1].rules = rules[:]
	testing.expect(t, choose(tablet, builds[:2], policy) == Decision{0, .Limit})
	policy.allowed = allowed[:]
	testing.expect(t, choose(tablet, builds[:1], policy) == Decision{0, .Limit})
}

@(test)
boot_roles_recheck_the_grant_before_programming :: proc(t: ^testing.T) {
	roles := [][]Rule{keyboard[:], pointer[:], gpu[:], block[:]}
	for declared, i in roles {
		for rule in declared {
			info: abi.Device_Info
			info.config[0], info.config[2] = rule.id, u32(rule.class)<<16
			for test, j in roles { testing.expect(t, accepts(&info, test) == (i == j)) }
			info.config[0] ~= 1<<16
			testing.expect(t, !accepts(&info, declared))
			info.config[0], info.config[2] = rule.id, 0
			testing.expect(t, !accepts(&info, declared))
		}
	}
}
