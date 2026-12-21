#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
object_limits_include_all_leaf_tables :: proc(t: ^testing.T) {
	for size in ([]u64{0, OBJECT_PAGES+1, max(u64)}) {
		testing.expect_value(t, object_cost(size), abi.INVALID)
	}
	for size in ([]u64{1, 167, 512, 513, 2025, OBJECT_PAGES}) {
		testing.expect_value(t, object_cost(size), int(size)+(int(size)+511)/512)
	}
}

@(test)
object_mapping_excludes_writers_and_rejects_upgrades :: proc(t: ^testing.T) {
	a, b := Space{user_pd=1}, Space{user_pd=2}
	o: Memory_Object
	for rights in ([]u64{0, abi.W, abi.X, abi.R|abi.X, max(u64)}) {
		testing.expect_value(t, mapping_slot(&o, &a, rights), abi.INVALID)
	}
	testing.expect_value(t, mapping_slot(&o, nil, abi.R), abi.DENIED)
	testing.expect_value(t, mapping_slot(&o, &a, abi.R|abi.W), 0)
	o.mappings[1] = {&a, 2, true}
	testing.expect_value(t, mapping_slot(&o, &b, abi.R), abi.BUSY)
	testing.expect_value(t, mapping_slot(&o, &b, abi.R|abi.W), abi.BUSY)
	o.mappings[1].write = false
	testing.expect_value(t, mapping_slot(&o, &a, abi.R|abi.W), abi.BUSY)
	testing.expect_value(t, mapping_slot(&o, &b, abi.R|abi.W), abi.BUSY)
	testing.expect_value(t, mapping_slot(&o, &b, abi.R), 0)
}

@(test)
object_identity_needs_live_owner_and_fresh_grant :: proc(t: ^testing.T) {
	store: Object_Store
	owner, other := Space{user_pd=1}, Space{user_pd=2}
	store.objects[0] = {owner=&owner, id=8, pages=1}
	store.objects[0].mappings[0] = {&other, 9, false}
	testing.expect_value(t, withdraw_mapping(&store, &other, 8, 9), abi.DENIED)
	testing.expect_value(t, withdraw_mapping(&store, &owner, 7, 9), abi.DENIED)
	testing.expect_value(t, withdraw_mapping(&store, &owner, 8, 0), abi.CLOSED)
	testing.expect_value(t, withdraw_mapping(&store, &owner, 8, 6), abi.CLOSED)
	testing.expect(t, store.objects[0].mappings[0].space == &other)
	store.last_id = max(int)
	testing.expect_value(t, map_object(&store, &owner, 8, &owner, abi.R), abi.NO_SPACE)
}
