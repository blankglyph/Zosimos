#+build !freestanding
package store

import "core:encoding/base64"
import "core:fmt"
import "core:testing"
import "os:abi"
import app "os:application"
import fs "os:storage"

// Only the offline parity test requests images. Transfer them through a pipe,
// never through an installed workspace. Synthetic seal payloads are inert.
compatibility_image :: proc(label: string, image: ^Image) {
	when #config(REGISTRATION_IMAGES, false) {
		encoded := base64.encode((cast(^[size_of(Image)]u8)image)[:])
		defer delete(encoded)
		fmt.printf("REGISTRATION %s %s\n", label, encoded)
	}
}

// Publish a fresh page through the normal alternating banks. Unknown fields
// must reach the decoder with valid checksums. Only "checksum" breaks one.
compatibility_record :: proc(t: ^testing.T, v: ^Volume, original: fs.Registration, label: string) {
	r := original
	switch label {
	case "supported":
	case "feature": r.build.requested |= 0x8000_0000
	case "owner": r.owner += 1
	case "scope": r.scope += 1
	case "policy": r.policy += 1
	case "pin": r.pinned = 1
	case "identity": r.installation[0] ~= 1
	case "rollback": r.previous[0] ~= 1
	case "mixed":
		r.build.requested |= 0x8000_0000
		r.previous[0] ~= 1
	case "checksum", "short":
	case: testing.fail(t)
	}
	used: [MAX_BLOCKS]bool
	occupied(v, &used)
	v.work = v.files
	entry := &v.work[by_id(&v.files, r.id)]
	block := u64(DATA)
	for block < v.device.blocks && used[block] { block += 1 }
	if block == v.device.blocks { testing.fail(t); return }
	page: Page
	copy(page[:], transmute([]u8)fs.registration_bytes(&r))
	if label == "short" { entry.size -= 1 }
	entry.first, entry.checksum = block, hash(page[:entry.size])
	if label == "checksum" { page[0] ~= 1 }
	testing.expect(t, transfer(v, .Write, block, &page))
	testing.expect_value(t, publish(v, v.root.next), 0)
}

compatibility_read :: proc(t: ^testing.T, v: ^Volume, key, text: string, revision: u64) -> Session {
	home := Session{kind=.Collection, id=1, write=true}
	doc, rc := child(v, &home, {action=.Open, writable=1}, key)
	testing.expect_value(t, rc, 0)
	h := fs.Header{action=.Read, revision=revision}
	got, status := request(v, &doc, &h, "")
	testing.expect(t, status == 0 && got == text)
	return doc
}

@(test)
registration_compatibility :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, b := fixture(t, &v, m)
	testing.expect_value(t, save(&v, &a, "original", 1), 0)
	testing.expect_value(t, save(&v, &b, "untouched", 1), 0)
	// A valid record precedes the one under test. No partial inventory.
	other := install_fixture(t, &v, "independent", "other", 2)
	expired := install_fixture(t, &v, "expired")
	previous := install_fixture(t, &v, "rollback")
	current := install_fixture(t, &v, "active")
	testing.expect(t, current.installation == previous.installation && current.id == previous.id &&
	               current.rollback == previous.active && current.previous == previous.build.digest)
	// An unfamiliar request is never permission to install or run anything.
	future := current.build
	future.requested |= 0x8000_0000
	s: Session
	testing.expect_value(t, prepare_install(&v, &s, future, true), abi.INVALID)
	hdr := app.Header{native_abi=future.native_abi, requested=future.requested, app_id=future.app_id,
	                  executable_size=1, length=future.length, command=future.command}
	copy(hdr.magic[:], transmute([]u8)string(app.MAGIC))
	testing.expect(t, app.check_manifest(&hdr, size_of(hdr)+1) != "")
	hdr.requested = app.OUTPUT
	testing.expect(t, app.check_manifest(&hdr, size_of(hdr)+1) == "")

	initial, device := m.stable, v.device
	cases := []string{"supported", "feature", "owner", "scope", "policy", "pin",
	                  "identity", "rollback", "mixed", "checksum", "short"}
	for label in cases {
		m.stable, m.cache = initial, initial
		testing.expect_value(t, mount(&v, device), 0)
		compatibility_record(t, &v, current, label)
		snapshot, step, generation := m.stable, m.step, v.root.generation
		m.cache = snapshot
		compatibility_image(label, &m.stable)
		status := mount(&v, device)
		if label == "short" {
			testing.expect(t, status == fs.CORRUPT && v.offline)
			h := fs.Header{action=.Prune}
			pruner := Session{kind=.Pruner}
			_, rc := request(&v, &pruner, &h, "")
			testing.expect(t, rc == fs.OFFLINE && m.step == step && m.stable == snapshot)
			continue
		}
		testing.expect(t, status == 0 && v.root.generation == generation, label)
		doc := compatibility_read(t, &v, "A", "original", 2)
		compatibility_read(t, &v, "B", "untouched", 2)
		loader := Session{kind=.Load_Root}
		records := [2]fs.Registration{current, other}
		for &r in records {
			key := string(r.build.command[:r.build.length])
			selected_doc, rc := select_command(&v, &loader, {action=.Select_Command}, key)
			if label == "supported" {
				testing.expect(t, rc == 0 && selected_doc.id == r.active && !selected_doc.write)
				h := fs.Header{action=.Selected}
				raw, found := request(&v, &selected_doc, &h, "")
				testing.expect(t, found == 0 && raw == fs.registration_bytes(&r))
				release(&v, &selected_doc)
			} else {
				testing.expect(t, rc == fs.CORRUPT && selected_doc.lease == 0, label)
			}
		}
		testing.expect(t, seal_matches(&v, current.active, current.build.digest) &&
		               seal_matches(&v, current.rollback, current.previous))
		if label != "supported" {
			// Current v1 treats even the valid, same-size feature as damage.
			testing.expect(t, v.registry_bad && v.read_only && v.damaged[by_id(&v.files, current.id)], label)
			testing.expect_value(t, save(&v, &doc, "edited", 2), abi.DENIED)
			root := Session{kind=.Registry_Root}
			for action in ([]fs.Action{.Inventory, .Prune_Access}) {
				_, rc := prepare_registry(&v, &root, {action=action}, "")
				testing.expect_value(t, rc, fs.CORRUPT)
			}
			remove := Session{kind=.Uninstall_Root}
			_, removal_rc := prepare_registry(&v, &remove, {action=.Prepare_Uninstall}, "")
			testing.expect_value(t, removal_rc, fs.CORRUPT)
			testing.expect_value(t, prepare_install(&v, &s, candidate("third", "greet", 3)), fs.CORRUPT)
			pruner := Session{kind=.Pruner}
			h := fs.Header{action=.Prune}
			live := fs.Live_Builds{version=fs.VERSION, volume=device.id}
			_, rc := request(&v, &pruner, &h, "", &live)
			testing.expect(t, rc == fs.CORRUPT && h.length == 0, label)
			testing.expect(t, m.step == step && m.stable == snapshot && m.cache == snapshot, label)
			continue
		}
		testing.expect(t, !v.registry_bad && !v.read_only)
		testing.expect_value(t, prepare_install(&v, &s, candidate("third", "greet", 3)), fs.EXISTS)
		testing.expect_value(t, save(&v, &doc, "edited", 2), 0)
		compatibility_image("edited", &m.stable)
		// Even an obsolete build survives while running. Missing liveness
		// cannot stand in for an empty, authoritative snapshot.
		h := fs.Header{action=.Prune}
		before := m.step
		testing.expect_value(t, prune(&v, &h, nil), fs.OFFLINE)
		live := fs.Live_Builds{version=fs.VERSION, volume=device.id, seals={0=expired.active}, digests={0=expired.build.digest}}
		testing.expect_value(t, prune(&v, &h, &live), 0)
		testing.expect(t, m.step == before && h.length == 0 && by_id(&v.files, expired.active) >= 0)
		collect(t, &v, 1)
		m.cache = m.stable
		testing.expect_value(t, mount(&v, device), 0)
		testing.expect(t, !v.registry_bad && !v.read_only && by_id(&v.files, expired.active) < 0 &&
		               v.registrations[0] == other && v.registrations[1] == current)
		compatibility_read(t, &v, "A", "edited", 3)
		compatibility_read(t, &v, "B", "untouched", 2)
		compatibility_image("pruned", &m.stable)
	}
}
