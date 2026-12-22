#+build !freestanding
package tiling

import "core:testing"

@(test)
split_recovery_remaps_lifetimes_and_forgets_closed_leaves :: proc(t: ^testing.T) {
	tree, _ := comparison(t)
	buf: [SPLIT_BYTES]u8
	n := save_splits(&tree,[]u64{1,3,4,2},buf[:])
	testing.expect(t,n == 28 && save_splits(&tree,[]u64{1,3,4},buf[:]) == 0)
	restored, ok := load_splits(buf[:n],[]u64{4,5,0,6})
	testing.expect(t,ok && !restored.can_undo && !split_member(&restored,1))
	out: [3]Rect
	input := Input{{0,0,1010,610},[]Window{{id=4},{id=6},{id=5}},10}
	testing.expect(t,plan_split(&restored,input,{},out[:]) == .Ok &&
	               out == {{0,0,600,610},{610,0,400,300},{610,310,400,300}})
}

@(test)
split_recovery_rejects_invalid_prefix_trees_and_aliases :: proc(t: ^testing.T) {
	tree, _ := comparison(t)
	buf: [SPLIT_BYTES]u8
	slots := []u64{1,2,3,4}
	n := save_splits(&tree,slots,buf[:])
	for limit in 0..<n {
		_, ok := load_splits(buf[:limit],slots)
		testing.expect(t,!ok)
	}
	for bad in ([][2]u8{{0,1},{1,2},{3,4},{4,99},{5,1},{12,1}}) {
		copy := buf
		copy[bad[0]] = bad[1]
		_, ok := load_splits(copy[:n],slots)
		testing.expect(t,!ok)
	}
	_, ok := load_splits(buf[:n],[]u64{7,7,8,9})
	testing.expect(t,!ok)
}

@(test)
policy_recovery_preserves_settings_and_rejects_foreign_formats :: proc(t: ^testing.T) {
	buf: [RECOVERY_BYTES]u8
	for settings in ([]Settings{{MASTER_RIGHT,603,2,13},{GRID_COLUMNS,0,0,9},{MONOCLE,0,0,0}}) {
		n := save_policy(settings,nil,nil,buf[:])
		got, tree, ok := load_policy(buf[:n],nil)
		testing.expect(t,ok && got == settings && tree == {})
		_, _, ok = load_policy(buf[:n+1],nil)
		testing.expect(t,!ok)
	}
	for id in ([]u8{MASTER_LEFT,RECURSIVE,88}) {
		buf[0] = id
		_, _, ok := load_policy(buf[:7],nil)
		testing.expect(t,!ok)
	}
}
