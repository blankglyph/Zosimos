"""Disposable qcow2 media far larger than the host file, read back without QEMU."""
import struct

BITS = 21
CLUSTER = 1 << BITS
ENTRIES = CLUSTER//8
IN_USE = 1 << 63  # refcount is exactly one, so QEMU writes in place


class SparseDisk:
    """Only clusters that were ever written exist, so a stray write is visible."""

    def __init__(self, path, size):
        self.path, self.size = path, size
        self.tables = -(-size//(CLUSTER*ENTRIES))
        with path.open("xb") as f:
            # Header, refcount table, refcount block and L1 table, one cluster each.
            f.write(struct.pack(">4sIQIIQIIQQIIQ", b"QFI\xfb", 2, 0, 0, BITS, size, 0, self.tables,
                                3*CLUSTER, CLUSTER, 1, 0, 0))
            f.seek(CLUSTER)
            f.write(struct.pack(">Q", 2*CLUSTER))
            f.truncate(4*CLUSTER)
        self.count(4)

    def count(self, clusters):
        assert clusters <= CLUSTER//2
        with self.path.open("r+b") as f:
            f.seek(2*CLUSTER)
            f.write(struct.pack(">H", 1)*clusters)

    def clusters(self):
        """Every written cluster of the medium and its place in the host file."""
        found = {}
        with self.path.open("rb") as f:
            f.seek(3*CLUSTER)
            for i, table in enumerate(struct.unpack(f">{self.tables}Q", f.read(8*self.tables))):
                if not table:
                    continue
                f.seek(table & ~IN_USE)
                for j, entry in enumerate(struct.unpack(f">{ENTRIES}Q", f.read(CLUSTER))):
                    if entry:
                        assert entry >> 62 == 2 and not entry & (CLUSTER-1), hex(entry)
                        found[i*ENTRIES+j] = entry & ~IN_USE
        return found

    def fill(self, first, data):
        """Before first use only. Store whole clusters starting at a cluster boundary."""
        assert first % CLUSTER == len(data) % CLUSTER == 0 and first+len(data) <= self.size
        with self.path.open("r+b") as f:
            for at in range(0, len(data), CLUSTER):
                table, slot = divmod((first+at)//CLUSTER, ENTRIES)
                f.seek(3*CLUSTER+8*table)
                where, = struct.unpack(">Q", f.read(8))
                end = f.seek(0, 2)
                if not where:
                    where = end | IN_USE
                    f.truncate(end+CLUSTER)
                    f.seek(3*CLUSTER+8*table)
                    f.write(struct.pack(">Q", where))
                    end += CLUSTER
                f.seek((where & ~IN_USE)+8*slot)
                f.write(struct.pack(">Q", end | IN_USE))
                f.seek(end)
                f.write(data[at:at+CLUSTER])
            end = f.seek(0, 2)
        self.count(end//CLUSTER)

    def read(self, first, size):
        assert first % CLUSTER == size % CLUSTER == 0
        found = self.clusters()
        with self.path.open("rb") as f:
            parts = []
            for i in range(first//CLUSTER, (first+size)//CLUSTER):
                f.seek(found.get(i, 0))
                parts.append(f.read(CLUSTER) if i in found else bytes(CLUSTER))
        return b"".join(parts)
