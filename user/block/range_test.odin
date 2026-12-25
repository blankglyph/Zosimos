#+build !freestanding
package block

import "core:testing"
import fs "os:storage"
import "os:store"

@(test)
block_grant_is_private_to_one_attached_lifetime :: proc(t: ^testing.T) {
	g := fs.Block_Grant{version=fs.BLOCK_GRANT_VERSION, lifetime=13}
	testing.expect(t, !valid_grant(g, 13))
	g.volumes[1] = {region={100,5,90,3}, layout={kind=.Raw}}
	testing.expect(t, valid_grant(g, 13) && !valid_grant(g, 12))
	g.lifetime = 0
	testing.expect(t, !valid_grant(g, 0))
	g.lifetime, g.version = 13, 0
	testing.expect(t, !valid_grant(g, 13))
	g.version, g.volumes[1].layout.kind = fs.BLOCK_GRANT_VERSION, .None
	testing.expect(t, !valid_grant(g, 13))
	g.volumes[1].layout.kind = .Raw
	testing.expect(t, valid_grant(g, 13))
	for bad in ([]fs.Block_Range{{100,0,0,3}, {100,0,store.DATA,3}, {100,100,1,3},
	                            {100,11,90,3}, {max(u64),max(u64)-3,90,3},
	                            {100,0,90,0}, {100,0,90,2}, {100,0,90,7},
	                            {max(u64),0,store.MAX_BLOCKS+1,3}}) {
		// One bad entry spoils the packet, whatever else it holds.
		g.volumes[0] = {region={100,5,90,3}, layout={kind=.Raw}}
		g.volumes[1].region = bad
		testing.expect(t, !valid_grant(g, 13))
	}
}

@(test)
block_window_checks_capacity_units_and_ata_limit :: proc(t: ^testing.T) {
	r := fs.Block_Range{100,3,90,3}
	for sectors in ([]u64{0,799,801,807,808,max(u64)}) {
		_, ok := bind_window(r, sectors, 8, false)
		testing.expect(t, !ok)
	}
	for count in ([]u32{0,2,16}) {
		_, ok := bind_window(r, 100*u64(count), count, false)
		testing.expect(t, !ok)
	}
	r.medium_blocks = 1<<45
	r.first = r.medium_blocks-r.blocks
	w, fits := bind_window(r, 1<<48, 8, true)
	last, ok := plan_command(w, {1,89,1}, 0)
	testing.expect(t, fits && ok && last.lba+u64(last.count)-1 == (1<<48)-1)
	r.medium_blocks += 1
	_, fits = bind_window(r, (1<<48)+8, 8, true)
	testing.expect(t, !fits)
}

@(test)
block_requests_are_relative_and_cannot_escape :: proc(t: ^testing.T) {
	for sectors in ([]u32{1,8}) {
		w, valid := bind_window({100,3,90,3}, 100*u64(sectors), sectors, false)
		testing.expect(t, valid)
		for i in 0..<90 {
			for op in ([]store.Operation{.Read,.Write}) {
				cmd, ok := plan_command(w, {u64(op),u64(i),2}, 1)
				testing.expect(t, ok && cmd == Command{op,u64(3+i)*u64(sectors),sectors})
			}
		}
		for request in ([]fs.Block_Request{{0,90,2}, {1,90,2}, {1,max(u64),2},
		                                  {0,0,0}, {1,0,1}, {2,1,2}, {3,0,2}, {4,0,2},
		                                  {5,0,2}, {max(u64),0,2}}) {
			_, ok := plan_command(w, request, 1)
			testing.expect(t, !ok)
		}
		flush, ok := plan_command(w, {2,0,2}, 1)
		testing.expect(t, ok && flush == Command{op=.Flush})
	}
}

@(test)
block_read_grant_never_permits_mutation :: proc(t: ^testing.T) {
	w, valid := bind_window({100,3,90,fs.BLOCK_READ}, 800, 8, false)
	testing.expect(t, valid)
	_, read := plan_command(w, {0,0,1}, 0)
	_, write := plan_command(w, {1,0,1}, 0)
	_, flush := plan_command(w, {2,0,1}, 0)
	testing.expect(t, read && !write && !flush)
}

@(test)
nvme_uses_the_active_format_including_upper_index_bits :: proc(t: ^testing.T) {
	ns: [4096]u8
	ns[25], ns[26] = 63, 0x61 // Format 49, distinct from format 1.
	ns[128+4+2], ns[128+49*4+2] = 9,12
	testing.expect(t, nvme_sectors_per_block(&ns) == 1)
	ns[25] = 48
	testing.expect(t, nvme_sectors_per_block(&ns) == 0)
	ns[26] = 1
	testing.expect(t, nvme_sectors_per_block(&ns) == 8)
	ns[132] = 8
	testing.expect(t, nvme_sectors_per_block(&ns) == 0)
	ns[132], ns[29] = 0,1
	testing.expect(t, nvme_sectors_per_block(&ns) == 0)
	ns[29], ns[134] = 0,10
	testing.expect(t, nvme_sectors_per_block(&ns) == 0)
}

@(test)
volumes_match_their_own_drive_and_never_overlap :: proc(t: ^testing.T) {
	named :: proc(c: u8) -> fs.Drive_Identity { serial: [20]u8; serial[0] = c; return fs.drive_identity(.Assigned, 0, serial) }
	heard :: proc(c: u8) -> fs.Drive_Identity { serial: [20]u8; serial[0] = c; return fs.drive_identity(.ATA, 0, serial) }
	part :: proc(c, id: u8, first: u64) -> fs.Block_Volume {
		return {{1000,first,90,3}, named(c), {kind=.GPT, partition={0=id}}}
	}
	expected := []fs.Block_Volume{part('A',1,100), part('A',2,190), part('B',3,100)}
	held: [fs.VOLUMES]Volume
	match_drive(held[:], expected, heard('B'), {child=4})
	match_drive(held[:], expected, heard('C'), {child=5})
	testing.expect(t, held[0].state == .Absent && held[2].state == .Found && held[2].unit.child == 4)
	match_drive(held[:], expected, heard('A'), {child=1})
	refuse_overlaps(held[:], expected)
	for v in held { testing.expect(t, v.state == .Found) }
	// A second drive with B's identity leaves only the volumes on A.
	match_drive(held[:], expected, heard('B'), {child=2})
	testing.expect(t, held[0].state == .Found && held[2].state == .Shared)
	for bad in ([]fs.Block_Volume{part('A',2,189), part('A',2,11), part('A',2,100), part('A',1,190), {{1000,190,90,3}, named('A'), {kind=.Raw}}}) {
		held = {}
		expected[1] = bad
		match_drive(held[:], expected, heard('A'), {child=1})
		match_drive(held[:], expected, heard('B'), {child=2})
		refuse_overlaps(held[:], expected)
		testing.expect(t, held[0].state == .Refused && held[1].state == .Refused && held[2].state == .Found)
	}
}
