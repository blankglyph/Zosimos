package drivers

// Compatibility data only. The caller owns the live device reference and
// binds each build key to one exact executable in the current catalogue.
Device :: struct {
	id, class_revision: u32,
}

Rule :: struct {
	id: u32, // Zero allows any vendor and device in this class.
	class: u16, // Base class and subclass, both required.
	first_revision, last_revision: u8,
}

Build :: distinct u32
Candidate :: struct {
	build: Build,
	rules: []Rule,
}

// Supplied by the policy owner for this device and role. A declaration
// cannot assign itself an approved key, preference or priority.
Policy :: struct {
	allowed: []Build,
	preferred, default_build: Build,
}

Reason :: enum {
	No_Match, Not_Approved, Ambiguous, Invalid, Limit,
	Preferred, Default, Only,
}
Decision :: struct {
	build: Build, // Always zero on refusal.
	reason: Reason,
}

MAX_BUILDS :: 16
MAX_RULES :: 8

valid_id :: proc "contextless" (id: u32) -> bool {
	return u16(id) != 0 && u16(id) != 0xffff && id != 0xffff0001
}

matches :: proc "contextless" (device: Device, rules: []Rule) -> (compatible, valid: bool) {
	if !valid_id(device.id) || len(rules) == 0 || len(rules) > MAX_RULES { return false, false }
	found := false
	for rule in rules {
		if rule.class == 0 || rule.class == 0xffff || rule.first_revision > rule.last_revision ||
		   rule.id != 0 && !valid_id(rule.id) { return false, false }
		if rule.id != 0 && rule.id != device.id { continue }
		revision := u8(device.class_revision)
		if u16(device.class_revision>>16) == rule.class &&
		   rule.first_revision <= revision && revision <= rule.last_revision { found = true }
		// Validate the whole declaration even when the first rule matches.
	}
	return found, true
}

contains :: proc "contextless" (builds: []Build, key: Build) -> bool {
	for build in builds { if build == key { return true } }
	return false
}

// Evaluate one complete, bounded catalogue. Never use enumeration order
// to resolve a tie. Successful selection conveys no hardware authority.
choose :: proc "contextless" (device: Device, candidates: []Candidate, policy: Policy) -> Decision {
	if len(candidates) > MAX_BUILDS || len(policy.allowed) > MAX_BUILDS { return {reason=.Limit} }
	if !valid_id(device.id) { return {reason=.Invalid} }
	eligible: [MAX_BUILDS]Build
	count := 0
	approved := false
	for candidate, i in candidates {
		if candidate.build == 0 { return {reason=.Invalid} }
		// Never parse an unauthorized declaration or let it veto a match.
		if !contains(policy.allowed, candidate.build) { continue }
		approved = true
		for previous in candidates[:i] {
			if candidate.build == previous.build { return {reason=.Invalid} }
		}
		if len(candidate.rules) > MAX_RULES { return {reason=.Limit} }
		compatible, valid := matches(device, candidate.rules)
		if !valid { return {reason=.Invalid} }
		if !compatible { continue }
		eligible[count] = candidate.build
		count += 1
	}
	if len(candidates) > 0 && !approved { return {reason=.Not_Approved} }
	if count == 0 { return {reason=.No_Match} }
	if contains(eligible[:count], policy.preferred) { return {policy.preferred, .Preferred} }
	if contains(eligible[:count], policy.default_build) { return {policy.default_build, .Default} }
	if count == 1 { return {eligible[0], .Only} }
	return {reason=.Ambiguous}
}
