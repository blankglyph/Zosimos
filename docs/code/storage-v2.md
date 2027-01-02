# Native filesystem v2, phase 1

The [record codec](../../shared/store_v2/record.odin) encodes and validates one inline object at a time. Run `make test-store-v2` for the [host tests](../../shared/store_v2/record_test.odin) without QEMU or a disk image. The running provider and image tools still use [native v1](storage.md). There is no v2 mount, allocator, tree writer or conversion path in this phase.

## Calling the codec

Import `v2 "os:store_v2"` with the same collection as the other shared packages. For example, a 4,097-byte file occupies two logical blocks. They may reside in reverse physical order.

```odin
round_trip :: proc "contextless" () -> bool {
    h := v2.Header{id = 9, parent = 1, revision = 1, size = 4097}
    runs := []v2.Extent{{0, 100, 1}, {1, 50, 1}}
    record, status := v2.encode_file(h, runs, volume_blocks = 128)
    if status != .Ok { return false }

    obj, result := v2.decode(record[:], volume_blocks = 128)
    if result != .Ok || obj.header != h { return false }
    decoded := obj.extents[:obj.extent_count]
    return len(decoded) == 2 && decoded[0] == runs[0] && decoded[1] == runs[1]
}
```

For `encode_directory`, supply a sorted slice of `Entry{id, name}` values and set the header size to the child count. On successful directory decode, use `obj.entries[:int(obj.header.size)]`. Names borrow the input bytes. Keep those bytes alive and unchanged until the last use of the names. The routines use fixed storage and require no heap allocation.

| Status | Meaning |
|---|---|
| `.Ok` | A complete inline record or decoded object is available. |
| `.Invalid` | The input violated a size, header, payload or configuration rule. |
| `.Needs_Tree` | Encoding stopped at the first entry that could not fit. A future tree writer must validate the entire input, including any remaining entries. |
| `.Unsupported` | The decoder recognized a tree or reserved inline data tag for the right object kind. Its payload was not interpreted. |

On any non-success status the returned record or object is zeroed. Only `.Ok` permits use. The caller supplies the volume's timestamp support and, for file extent bounds, its block count. Standalone tests default to timestamps off and the largest representable block count.

## R3 header

A record is exactly 192 bytes. All multibyte values are little-endian. Offsets below are absolute and independent of the in-memory Odin layout.

| Bytes | Field | Rule |
|---|---|---|
| 0–7 | Object ID | Nonzero |
| 8–15 | Parent ID | Must differ from the object ID. Root membership is a volume check. |
| 16–23 | Revision | Nonzero, independent of time |
| 24–31 | Logical size | File length in bytes or directory child count |
| 32–39 | Content checksum | Opaque in phase 1 |
| 40–47 | Commit token | Opaque in phase 1 |
| 48 | Kind | 1 file, 2 directory |
| 49 | Payload tag | 1 inline extents, 2 extent tree, 3 inline directory, 4 directory tree, 5 reserved inline file bytes |
| 50–51 | Flags | Only bit 0, `MTIME_VALID`, is defined |
| 52–55 | Payload bytes used | Unsigned count from 0 through 128 |
| 56–63 | Modification time | Signed nanoseconds since the Unix epoch |
| 64–191 | Payload | Every byte after the used portion must be zero |

Only kind/tag pairs 1/1 and 2/3 decode in phase 1. The decoder reports 1/2, 2/4 and 1/5 as unsupported and rejects every other pair. With timestamps disabled the flag and time must both be zero. With timestamps enabled, clear the flag and write zero for an unknown time. A set flag and zero denote the epoch. Time may move backwards and does not replace revisions or commit tokens.

## X1 inline extents

Each 24-byte extent contains three unsigned 64-bit fields at relative offsets 0, 8 and 16. These are the logical start, physical start and positive length in 4 KiB blocks. Logical coverage starts at zero and reaches exactly the file length rounded up to blocks. The last block may be partial. An empty file has no extents. Physical runs can be out of order but cannot overlap, wrap or end beyond the supplied block count.

The encoder merges neighbors contiguous in both address spaces. Five resulting runs occupy 120 bytes, leaving eight zero bytes. A sixth distinct run needs a tree. The decoder rejects a split that the encoder would have merged, so every accepted record has a stable byte representation. Sparse gaps and shared blocks are outside this format.

## D1 inline directories

Each entry stores a nonzero unsigned 64-bit child ID at relative offset 0, a one-byte name length at 8 and the exact UTF-8 bytes starting at 9. No terminator or alignment padding follows. Even unaligned IDs use little-endian byte access. Entries must exactly exhaust the declared payload and match the child count.

Use the [existing name rules](../../shared/storage/protocol.odin#L94). Names are 1–255 bytes, exclude NUL and slash, and cannot be `.` or `..`. Require strictly increasing bytewise order, with no case folding or normalization. A single 119-byte name fits exactly. Names of 120–255 bytes are valid and require an external leaf. Up to twelve single-byte names fit.

## Validation boundary

Record checks are local. A future volume reader must verify root membership, ID uniqueness, child existence and parent relationships, directory cycles, reserved blocks, allocation ownership across objects, tree references and data and page integrity. A successful decode alone cannot establish that a volume is safe to mount.

The [phase 1 tests](../../shared/store_v2/record_test.odin) compare both encoders with independent byte fixtures and exercise lengths, arithmetic overflow, timestamps, malformed entries, promotion and canonical re-encoding after single-bit mutations. A bit flip can produce another valid record. Corruption detection beyond structural checks belongs to the volume integrity design.
