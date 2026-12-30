"""Read the paired guest’s translations during a display loan and after writer restoration."""
import struct
from test_boot import memory

DIRECT = 0xffff800000000000
ADDRESS = 0x000ffffffffff000
NX = 1 << 63
GIB = 1 << 30


def inspect_loan(g, folder, k, grants, high, occupied, state):
    def read(addr, size, physical=False):
        return memory(g, folder, addr, size, physical=physical)

    def word(data, at=0):
        return struct.unpack_from("<Q", data, at)[0]

    def walk(root, va, *, uncached=False):
        # Compute effective rights across every level. Require 4 KiB leaves.
        frame, rights = root, 7
        for shift in (39, 30, 21, 12):
            entry = word(read(frame + ((va >> shift) & 511)*8, 8, True))
            if not entry & 1:
                return 0, 0
            assert not entry & 128
            frame = entry & ADDRESS
            rights = (rights & entry & 7) | ((rights | entry) & NX)
        assert entry & 0x98 == (0x18 if uncached else 0)  # PAT, PCD and PWT
        assert frame
        return frame, rights

    root = word(read(k["kernel::kernel_root"], 8))
    assert walk(root, 0) == walk(root, DIRECT) == (0, 0)
    text, rights = walk(root, 0x4000000)
    assert text != 0x4000000 and rights == 1
    assert walk(root, DIRECT+text) == (0, 0)
    assert walk(root, DIRECT+root) == (root, NX | 3)
    assert walk(root, DIRECT+3*GIB) == (0, 0)
    entries = read(k["kernel::physical_map"], 24584)
    ranges = list(struct.iter_unpack("<QQIB3x", entries[:24*word(entries, 24576)]))
    assert any(a <= text < b and kind == 2 for a, b, kind, _ in ranges)
    print("64 MiB descriptor", [r for r in ranges if r[0] <= 0x4000000 < r[1]],
          "linked text backed at", hex(text), flush=True)
    if occupied:
        assert any(a <= 0x4000000 < b and kind != 7 for a, b, kind, _ in ranges)
        assert walk(root, DIRECT+0x4000000) == (0, 0)
    # Four active devices own one eight-page queue each. Neither dormant
    # input device may get a driver or any pages in this pressure case.
    indices = {5: 0, 8: 4, 9: 3, 11: 5}
    assert grants.keys() == indices.keys()
    pinned = set()
    for slot, (_, task, _, info) in grants.items():
        data = read(info, 4096, True)
        driver = word(read(task+688, 8))
        index = indices[slot]
        grant = read(k["kernel::devices"]+120*index, 104)
        base, end = struct.unpack_from("<QQ", grant, 32)
        interrupt = word(grant, 64)
        assert end-base == word(data, 328) == 16384
        for off in range(0, 16384, 4096):
            assert walk(driver, 0x48000000+off, uncached=True) == (base+off, NX | 7)
        assert walk(driver, 0x48004000) == (0, 0)
        assert walk(driver, 0x30200000+(index << 21), uncached=True) == (interrupt, NX | 3)
        for addr in (base, interrupt):
            if addr < 512*GIB:
                assert walk(root, DIRECT+addr) == (0, 0)
        assert walk(driver, 0x48020000) == (info, NX | 5)
        for i, page in enumerate(struct.unpack_from("<8Q", data, 256)):
            assert walk(driver, 0x48010000+4096*i) == (page, NX | 7)
            assert page not in pinned
            pinned.add(page)
        if slot == 8:
            runs, = struct.unpack_from("<I", data, 340)
            for i in range(runs):
                base, size = struct.unpack_from("<QI", data, 344+i*16)
                assert 0 < size <= 16 << 20 and size % 4096 == 0
                pages = range(base, base+size, 4096)
                assert pinned.isdisjoint(pages)
                pinned.update(pages)
    assert len(pinned) == 4096 + 8 * len(indices)
    assert all(0 < p < 256 << 20 and p % 4096 == 0 for p in pinned)
    tasks = read(k["kernel::tasks"], 32*3424)
    live = {tasks[i+3088:i+3120].rstrip(b"\0"): i for i in range(0, len(tasks), 3424)
            if word(tasks, i+728)}
    objects = read(k["kernel::bulk_store"]+8, 12*840)
    loans = read(k["kernel::loans"], 12*96)
    roots = {name.decode(): word(tasks, at+688) for name, at in live.items()}
    worker = roots["compute"]
    assert walk(worker, 0x48010000) == (0, 0)
    assert (b"renderer" in live) == (not occupied)
    # Bind each protected key to the actual task and its Space, not
    # merely a matching credit somewhere in the reservation table.
    roles = {5: "display", 7: "scene"}
    if not occupied:
        roles[20] = "renderer"
    for key, role in roles.items():
        slot = state["reserves"][key][0]
        assert live[role.encode()] == slot*3424
        assert word(tasks, slot*3424+720) == k["kernel::reservations"]+32*slot

    bundles = {}
    for ident, item in state["objects"].items():
        owner = item["owner"]
        if owner not in ("scene", "retained", "renderer"):
            continue
        slot, pages = item["slot"], item["pages"]
        offset = slot*840
        assert word(objects, offset+8) == ident and not item["pending"]
        first = word(objects, offset+24)
        assert first == 8+4*slot
        va = 0x40000000+(first << 21)
        # The asynchronous scene has a reader pointer. A synchronous
        # staging call has only its withdrawn writer and read mapping.
        [(role, grant, write)] = item["mappings"]
        assert grant and (not write or (owner == role and owner in ("scene", "renderer")))
        reader = word(loans, slot*96+32)
        expected = k["kernel::tasks"]+live[role.encode()] if item["reading"] else 0
        assert reader == expected
        if item["writer"]:
            assert word(loans, slot*96) == word(objects, offset)
            assert word(loans, slot*96+8) == ident+1
            assert word(loans, slot*96+16) == 1
        tables = struct.unpack_from("<4Q", objects, offset+40)
        count = (pages+511)//512
        assert all(tables[:count]) and not any(tables[count:])
        frames = []
        for table in tables[:count]:
            assert table % 4096 == 0
            n = min(512, pages-len(frames))
            entries = struct.unpack(f"<{n}Q", read(table, 8*n, True))
            assert all(e & 1 for e in entries)
            frames.extend(e & ADDRESS for e in entries)
        backing = (*tables[:count], *frames)
        assert len(set(backing)) == pages+count and pinned.isdisjoint(backing)
        assert all((p >= 4*GIB) == high for p in [worker, roots["scene"], roots[role], *backing])
        assert all(set(backing).isdisjoint(previous) for previous in bundles.values())
        bundles[ident] = backing
        # Check every leaf boundary as well as the middle and last page.
        for i in sorted({0, pages//2, pages-1, *range(512, pages, 512)}):
            addr = va+4096*i
            for task in ("scene", "renderer", "display", "compute"):
                if task in roots:
                    want = (frames[i], NX | (7 if write else 5)) if task == role else (0, 0)
                    assert walk(roots[task], addr) == want, (ident, task, i, want)
            assert walk(worker, DIRECT+frames[i]) == (frames[i], NX | 1)
        print("Buffer", ident, owner, pages, "pages", count, "tables", hex(va),
              "mapped by", role, grant, "write" if write else "read",
              "physical", hex(min(frames)), "through", hex(max(frames)),
              "DMA ceiling observed", hex(max(pinned)+4096), flush=True)
    return bundles
