"""Read the paired guest's actual translations while a display loan is held."""
import struct
from test_boot import memory

DIRECT = 0xffff800000000000
ADDRESS = 0x000ffffffffff000
NX = 1 << 63
GIB = 1 << 30


def inspect_loan(g, folder, k, grants, high, occupied):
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
    scene = k["kernel::tasks"] + live[b"scene"] + 688
    objects = read(k["kernel::bulk_store"]+8, 12*840)
    obj, = [i for i in range(0, len(objects), 840) if word(objects, i) == scene]
    owner, ident, pages, first, pending, table = struct.unpack_from("<6Q", objects, obj)
    assert pages == 333 and not pending and ident
    va = 0x40000000+(first << 21)
    writer, reader, worker = [word(tasks, live[n]+688) for n in (b"scene", b"display", b"compute")]
    assert walk(worker, va) == walk(writer, va) == (0, 0)
    assert walk(worker, 0x48010000) == (0, 0)
    leaves = struct.unpack("<333Q", read(table, pages*8, True))
    frames = [e & ADDRESS for e in leaves]
    assert len(set(frames)) == pages and pinned.isdisjoint(frames)
    assert all((p >= 4*GIB) == high for p in [writer, reader, worker, table, *frames])
    for i in (0, 166, 332):
        frame = frames[i]
        assert walk(reader, va+4096*i) == (frame, NX | 5)
        assert walk(worker, DIRECT+frame) == (frame, NX | 1)
    print("Held front", hex(va), "table", hex(table), "physical", hex(min(frames)),
          "through", hex(max(frames)), "DMA ceiling observed", hex(max(pinned)+4096), flush=True)
