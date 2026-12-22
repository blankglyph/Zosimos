#+build !freestanding
package drivers

import "core:testing"
import "os:abi"

@(test)
recovery_uses_the_current_coordinator_once :: proc(t: ^testing.T) {
	c: Coordinator
	w := Driver_Watch{binding={3,4,5,6}}
	o := Observation{w.binding,.Active,true}
	testing.expect(t, start_coordinator(&c, 2) && !start_coordinator(&c, 2))
	old := begin_review(&c, &w, o)
	lose_coordinator(&c, old.session)
	testing.expect(t, begin_review(&c, &w, o) == {})
	testing.expect(t, start_coordinator(&c, 2))
	now := begin_review(&c, &w, o)
	lose_coordinator(&c, old.session)
	testing.expect(t, old.serial == now.serial && old.session != now.session)
	testing.expect(t, !finish_review(&c, &w, old, o, .Keep))
	testing.expect(t, finish_review(&c, &w, now, o, .Keep))
	testing.expect(t, !finish_review(&c, &w, now, o, .Keep))
	lose_coordinator(&c, now.session)
	testing.expect(t, !start_coordinator(&c, 2))
	c = {session=max(u64)}
	testing.expect(t, !start_coordinator(&c, max(u64)))
	c = {session=1, online=true, serial=max(u64)}
	testing.expect(t, begin_review(&c, &w, o) == {})
}

@(test)
owner_loss_stops_only_its_dependents :: proc(t: ^testing.T) {
	// Two functions share an owner, another group shares that owner
	// deliberately and a simple device has its own driver as owner.
	watches := [4]Driver_Watch{{binding={1,10,21,31}}, {binding={1,10,22,32}},
	                          {binding={2,10,23,33}}, {binding={3,24,24,34}}}
	for phase in ([]abi.PCI_Grant_State{.Prepared,.Active}) {
		ws := watches
		c: Coordinator
		testing.expect(t, start_coordinator(&c, 1))
		o := Observation{ws[0].binding,phase,true}
		r := begin_review(&c, &ws[0], o)
		lose_owner(ws[:], 10)
		testing.expect(t, !finish_review(&c, &ws[0], r, o, .Keep))
		for &w in ws[:3] {
			testing.expect(t, begin_review(&c, &w, {w.binding,.Active,true}) == {})
		}
		safe := Observation{ws[3].binding,.Active,true}
		ok := begin_review(&c, &ws[3], safe)
		testing.expect(t, finish_review(&c, &ws[3], ok, safe, .Keep))
	}
}

@(test)
pending_exit_survives_restarts_until_quarantine_is_observed :: proc(t: ^testing.T) {
	c: Coordinator
	w := Driver_Watch{binding={1,2,3,4}}
	live := Observation{w.binding,.Active,true}
	dead := Observation{w.binding,.Quarantined,false}
	testing.expect(t, start_coordinator(&c, 3))
	old := begin_review(&c, &w, live)
	invalid := Driver_Watch{binding={1,0,3,4}}
	testing.expect(t, !retain_exit(&invalid, invalid.binding, .Faulted))
	testing.expect(t, !retain_exit(&w, {1,2,7,4}, .Faulted))
	testing.expect(t, retain_exit(&w, w.binding, .Faulted))
	testing.expect(t, !retain_exit(&w, w.binding, .Exited))
	testing.expect(t, !finish_review(&c, &w, old, live, .Keep))
	testing.expect(t, reconcile(begin_review(&c, &w, live)) == .Hold)
	uncollected := begin_review(&c, &w, dead)
	lose_coordinator(&c, c.session)
	testing.expect(t, w.exit == .Faulted && !w.acknowledged)
	testing.expect(t, start_coordinator(&c, 3))
	replay := begin_review(&c, &w, dead)
	testing.expect(t, !finish_review(&c, &w, uncollected, dead, .Offline))
	testing.expect(t, !finish_review(&c, &w, replay, dead, .Keep))
	testing.expect(t, !w.acknowledged)
	current := begin_review(&c, &w, dead)
	testing.expect(t, finish_review(&c, &w, current, dead, .Offline))
	testing.expect(t, w.acknowledged && begin_review(&c, &w, dead) == {})
}

@(test)
grant_or_instance_changes_require_fresh_review :: proc(t: ^testing.T) {
	c: Coordinator
	w := Driver_Watch{binding={1,2,3,4}}
	live := Observation{w.binding,.Active,true}
	testing.expect(t, start_coordinator(&c, 1))
	for phase in ([]abi.PCI_Grant_State{.Unknown,.Prepared,.Quarantined}) {
		testing.expect(t, reconcile(begin_review(&c, &w, {w.binding,phase,false})) == .Hold)
	}
	testing.expect(t, reconcile(begin_review(&c, &w, {w.binding,.Active,false})) == .Hold)
	for changed in ([]Observation{{{7,2,3,4},.Active,true}, {{1,7,3,4},.Active,true},
	                             {{1,2,7,4},.Active,true}, {{1,2,3,7},.Active,true},
	                             {w.binding,.Prepared,true}, {w.binding,.Active,false}}) {
		r := begin_review(&c, &w, live)
		testing.expect(t, !finish_review(&c, &w, r, changed, .Keep))
		testing.expect(t, !finish_review(&c, &w, r, live, .Keep))
	}
}
