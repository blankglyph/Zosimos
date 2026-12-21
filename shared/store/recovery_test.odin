#+build !freestanding
package store

import "core:testing"
import fs "os:storage"

@(test)
recover_each_metadata_page :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, _ := fixture(t, &v, m)
	d := v.device
	// Distinct contents in both halves of every page exercise all XOR inputs.
	// Vacant entries are ignored by the graph but covered by every digest.
	for &f, i in v.files[7:] {
		for &b, j in f.name { b = u8(i*37+j) }
	}
	for rev in 1..=2 {
		testing.expect_value(t, save(&v, &a, "saved", u64(rev)), 0)
		root, files := v.root, v.files
		slot := root.generation%2
		// Even a checksummed page delivered to the wrong position is a loss.
		m.cache[slot] = m.stable[slot+SECOND]
		testing.expect_value(t, mount(&v, d), 0)
		testing.expect(t, v.root == root && v.files == files)
		for i in 0..<PAGES+2 {
			block := 2+slot*PAGES+u64(i)
			if i >= PAGES { block = slot+u64(i-PAGES)*SECOND }
			for mode in 0..<3 {
				m.cache = m.stable
				m.unreadable[block] = mode == 0
				if mode == 1 { m.cache[block][4095] ~= 1 }
				if mode == 2 { m.cache[block] = {} }
				step := m.step
				testing.expect_value(t, mount(&v, d), 0)
				testing.expect(t, v.root == root && v.files == files && m.step == step)
				m.unreadable[block] = false
			}
		}
	}
}

@(test)
reject_ambiguous_metadata :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, _ := fixture(t, &v, m)
	d := v.device
	testing.expect_value(t, save(&v, &a, "saved", 1), 0)
	testing.expect_value(t, v.root.generation, 4)
	for block in ([]int{0, SECOND, 3}) {
		m.cache = m.stable
		m.cache[block][51] ~= 1
		m.cache[2][250] ~= 1
		testing.expect_value(t, mount(&v, d), fs.CORRUPT)
		testing.expect(t, v.offline && publish(&v, 9) == fs.OFFLINE)
	}
	// Consistent page and record checksums cannot excuse a bad bank digest.
	m.cache = m.stable
	for block in ([]int{0, SECOND}) {
		rec := cast(^Record)&m.cache[block]
		rec.meta.root.digest ~= 1
		rec.checksum = hash(m.cache[block][:len(Page)-8])
	}
	testing.expect_value(t, mount(&v, d), fs.CORRUPT)
	// Both copies check out individually but disagree about the same generation.
	m.cache = m.stable
	rec := cast(^Record)&m.cache[SECOND]
	rec.meta.root.next += 1
	rec.checksum = hash(m.cache[SECOND][:len(Page)-8])
	testing.expect_value(t, mount(&v, d), fs.CORRUPT)
	// Either new root alone can commit, even if the other still describes
	// the preceding use of the slot. Its old parity must never be borrowed.
	m.cache = m.stable
	m.cache[0] = {}
	testing.expect_value(t, mount(&v, d), 0)
	before := m.stable
	testing.expect_value(t, save(&v, &a, "new", 2), 0)
	for block in ([]int{1, SECOND+1}) {
		m.cache = m.stable
		m.cache[block] = before[block]
		testing.expect_value(t, mount(&v, d), 0)
		testing.expect_value(t, v.root.generation, 5)
		m.cache[2+PAGES][0] ~= 1
		testing.expect_value(t, mount(&v, d), fs.CORRUPT)
	}
	// Reconstruct the exact bytes of a malformed graph. It must still fail.
	m.cache = m.stable
	testing.expect_value(t, mount(&v, d), 0)
	v.work = v.files
	v.work[5].first = DATA-1
	testing.expect_value(t, publish(&v, v.root.next), 0)
	m.cache[2][0] ~= 1
	testing.expect_value(t, mount(&v, d), fs.CORRUPT)
}
