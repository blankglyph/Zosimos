# Migrating to native ABI 22

Start with the ABI version your program uses and apply each later change. The sections describe historical steps. Use the current `abi.VERSION` (22) for the final build. See the [native ABI](../code/abi.md) for the current interface.

## Migrating from ABI 21

Rebuild the image with `make -B image` and update explicit version checks to 22. Calls 0–39 retain their numbers and page layouts. [Call 40](../code/abi.md#calls-into-the-kernel) lets a receiver consume proof that an offered endpoint targets itself. Use `rt.accept_local(expected)` when a service needs its own method back. Use `rt.accept_endpoint` for a transferable copy. Call 41, POWER, is private to init. Only the main graphical shells get the [guest power endpoint](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes).

Rebuild storage clients and providers together for [wire version 11](../code/storage.md#protocol). Use matching [editor and shell save protocols](../code/storage.md#editor-save-recovery). The shell now obtains [replacement approval](../code/storage.md#installation-records) for an exact plan. Remove the writable flag from installation plans. Upgrade init and the main shell together for the separate [personal removal grant](../code/storage.md#personal-uninstall). Include the private `appload` role on persistent grid images. [Command selection and live build queries](../code/storage.md#installed-command-selection) use the existing ABI 22 mechanisms. Replace single-name directory Next calls with `fs.next_entry` on an `fs.Listing`. Ancestry Next is unchanged. Use the two narrow move grants for same-volume document moves. The approval change leaves the disk layout alone. Volumes predating [protected metadata](../design/decisions.md#074--recover-the-latest-committed-metadata) need an [offline conversion](storage.md#convert-a-workspace-from-before-v010) with v0.1.0’s tools.

## Migrating from ABI 20

Rebuild the loader, kernel and programs with `make -B image`. Set explicit version checks to 21. Calls 0–37 keep their numbers. Reserve bytes 3752–3767 in the private page for the [request result](../code/abi.md#waitable-requests). Calls 38 and 39 are optional. Handle CANCELLED (−12) and distinguish rejected requests from uncertain outcomes. Servers using raw REPLY can also see ABANDONED after accepted cancellation.

Upgrade [managed launch](../code/abi.md#managed-commands) participants to protocol 2 together. Register with `rt.begin_command`, track the returned ID before lookup and use its ticket to launch. Remove reads of `Command.id`. Ordinary launchers and application input remain unchanged.

## Migrating from ABI 19

Rebuild the loader, kernel and programs together with `make -B image`. Update explicit version checks to 20. Calls 0–34 keep their numbers. [Calls 35–37](../code/abi.md#calls-into-the-kernel) add optional task inspection and termination for authorized creators. A wait grant alone remains sufficient to collect a child.

Handle completion tag 3 (`.Terminated`) separately from normal exit and CPU faults. Its zero exit field does not indicate success. When a caller dies after acceptance, REPLY returns ABANDONED (−11) once with no transfer. Use `rt.reply` to release an unsent handle automatically. Custom reply loops must clean up their own handle. Check committed work before retrying.

The private [foreground protocol](../code/abi.md#managed-commands) and keyboard status changed with the desktop services. Ordinary programs retain their existing input, output and editing messages.

## Migrating from ABI 18

Rebuild the loader, kernel and programs together with `make -B image`. Update explicit version checks to 19. The 35 call numbers stay the same. [Startup](../code/abi.md#program-entry) grows from 1,616 to 1,624 bytes. The kernel appends a 64-bit `private_pages` count at offset 1,616 and ignores any staged value. Ordinary applications can rebuild unchanged and receive zero pages.

Raw START callers must set argument four to zero unless init has authorized private storage for that role. For an authorized count `n`, budget `n` data frames plus `ceil(n / 512)` table frames. The base and permissions are fixed. Existing MAP and public launch requests cannot create this mapping.

## Migrating from ABI 17

Rebuild the loader, kernel and programs together with `make -B image`. Update explicit version checks to 18. The 35 call numbers and record layouts are unchanged. CALL, WAIT and indefinite single-child WAIT_ANY can return [DEADLOCK](../code/abi.md#circular-waits) (−10). Leave outstanding replies intact and change the dependency before retrying. A refused wait retains its handle.

If the parent hosts the child’s WRITE endpoint, [capture the output](../code/abi.md#choosing-output) on a dedicated receiver or dispatch incoming work alongside child readiness. Exercise both arrival orders.

## Migrating from ABI 16

Rebuild the complete image with `make -B image` and update explicit VERSION checks to 17. Startup and wait records retain their layouts. Only the factory can use CREATE_RESERVED (33) and RETIRE_RESERVATION (34). Application launch and wait APIs are unchanged. The private console setup now offers zero endpoints. Diagnostic readers use a dedicated INIT_LOG grant. The boot desktop receives a scene exit endpoint instead of a raw wait for its compositor.

## Migrating from ABI 15

Rebuild the loader, kernel and all programs with `make -B image`. Update explicit VERSION checks to 16. Existing users of `rt.wait_any` can rebuild unchanged. For multiple independent bindings, use [`rt.wait_events` or `rt.wait_until`](../code/abi.md#waitable-events). Handle closure before using ready data from the affected binding. Keep processing unrelated readiness and expiry.

Direct callers of WAIT_ANY must pass the fourth argument explicitly. Use 0 for relative milliseconds or 1 for an absolute nanosecond deadline from MONOTONIC_NS (32). On status 0 copy the 24 bytes at `BUFFER + 3768` before reusing the page. The fields are ready slots, closed slots and flags, each a `u64`. Bit 0 of flags is expiry. Retain the full submitted handles for matching.

## Migrating from ABI 14

Rebuild all components with `make -B image`. The startup record grows from 1600 to 1616 bytes. START fills the new display fields. Only init can request the optional [Q35 diagnostic display](../../tools/test_display.py#L118) for a building child with ATTACH slot 4. Existing programs need no new endpoint, and the message, handle and storage layouts are unchanged. Update numeric checks to version 15.

## Migrating from ABI 13

Rebuild the whole image with `make -B image`. The optional [boot framebuffer](../manual/03-boot.md#36-display-discovery) extends the shared handoff, so the kernel rejects a version 13 loader. Native calls, startup arguments and the storage format are unchanged. This was the version 14 change. Apply the version 15 changes above as well.

## Migrating from ABI 12

Run `make -B image` to rebuild the loader, kernel and apps together. The boot record now carries ACPI fields. Use `abi.HANDLE_COUNT` for the 32 startup labels and handle list. Read the list at `abi.HANDLES_OFFSET` (3792) and obtain slots with `abi.slot_of`. The 48-byte completion record stays at offset 4048. Treat full handles as opaque.

Use named grants for the serial IRQ, shell resolver and storage objects. Existing applications still receive only their delegated endpoints. [Calls 27–31](../code/abi.md#calls-into-the-kernel) add endpoint inspection, device setup, endpoint derivation and interrupt handling. The [storage protocol](../code/storage.md) has a separate version.

## Migrating from ABI 11

Rebuild the loader, kernel and all programs together. The console must offer init a diagnostic endpoint during [startup](../code/abi.md#shell-supervision). Shell substitutes still use the same boot role and grants. Direct RECEIVE callers must set the second argument to zero to block or `abi.RECEIVE_POLL` to poll. The default native wrappers still block. [Decision 017](../design/decisions.md#017--supervise-the-shell-in-init) records the recovery policy.

## Migrating from ABI 10

Rebuild all components together. Replace launches that need terminal output with `rt.launch_with_output(rt.handle(protocol.OUTPUT), name, ..args)`. Leave silent launches unchanged. For custom grants, include `{protocol.OUTPUT, sink}` in the list passed to `rt.launch_on`. Reserve one offer slot and one payload byte for it. A previously full 512-byte launch must omit output or reduce its payload. [Decision 016](../design/decisions.md#016--delegate-output-at-launch) describes the authority change.

Direct users of ACCEPT_ENDPOINT must pass zero in both argument registers for unrestricted acceptance, or a method and expected reply kind for checked acceptance. The native wrapper supplies zero defaults.

## Migrating from ABI 9

Rebuild the whole image. The [launch encoding](../code/abi.md#structured-launch) is unchanged, but older runtimes reject valid vectors of 128–255 arguments. Use `rt.Args` for storage. Its 255 descriptors occupy 4,080 bytes on x86-64. Keep passing it by pointer. The 512-byte message budget includes grant labels, the selector and all counts. The shell keeps its 256-byte input limit. [Decision 015](../design/decisions.md#015--derive-argument-limits-from-the-launch-format) records the boundary tests.

## Migrating from ABI 8

ABI 9 changes `Startup` and the boot bundle. Rebuild the loader, kernel, init and all programs together. Use `rt.program()` for the exact public selector. Code reading `Startup.name` directly must switch to `Startup.label` and `label_len` for diagnostics only. `Startup.data` now begins with a counted selector before the argument count. Use `rt.args` for arguments. Generate the new `apps` index with [the bundle builder](../../tools/bundle.py). [Decision 014](../design/decisions.md#014--separate-executable-selection-from-boot-packaging) explains the change.

## Updating a native program

Rebuild the loader, kernel and applications together with `make -B image`. Run `make test` for the [host and QEMU checks](lab.md#serial-logs). The shell banner identifies the release. The shared [`VERSION`](../../shared/abi/abi.odin#L14) identifies the binary interface.

1. **Resolve authority by name.** Use `rt.handle(protocol.OUTPUT)` and check for a negative result. An ordinary app receives output only by explicit delegation. A launcher can supply extra endpoints with `rt.launch_on`. The `os.` prefix belongs to init.
2. **Pass arguments separately.** Use `rt.launch_with_output(output, "echo", "a  b", "")`. The child reads two arguments with `rt.args(&storage)`. The executable name comes from `rt.program()`. A caller with a custom launch grant uses `rt.launch_on` with that handle.
3. **Check progress on failure.** If `rt.write_all(output, "abcdef")` returns `(3, abi.NO_SPACE)`, the service acknowledged `abc`. Resending all six bytes would repeat that prefix. Decide whether recovery permits sending `def`. Acknowledgement alone gives no durability guarantee.
4. **Separate observation from collection.** Use `rt.wait_any` to observe readiness and `rt.ready` to test each original handle. Check a negative wait result first. On child readiness call `result, rc := rt.wait(child)` once. Inspect `result.kind` only when `rc == 0`. An exit code of −2 is a valid child result even though a rejected WAIT can return −2 as its status.
5. **Release what you own.** Close a wait you will never collect. Close an invalidated endpoint to free its slot. After a successful move, close or WAIT, discard the consumed handle. A failed move leaves the sender's handle intact.

### Calling the kernel directly from ABI 7 code

Most programs can use the [native wrappers](../code/native.md). Code that invokes the trap directly needs these changes. See the [syscall table](../code/abi.md#calls-into-the-kernel) and [private buffer layout](boot-and-memory.md#how-the-private-buffer-is-shared-between-operations) for the full contract.

| Operation | ABI 8 requirement |
|---|---|
| Handle lookup | Keep the full positive integer. Use bare slots only where an API explicitly takes a slot, such as a child grant destination or STARTUP_HANDLE. |
| CALL | Write up to eight full handles to the handle list. Pass the number of offers as the second argument. The third argument selects the expected reply contract. |
| MAKE_WAIT | Store the positive return value as the new wait handle. The control handle becomes stale even though both occupy the same slot. |
| WAIT_ANY | Supply one list of full handles, ordinary watches first. Pass total count, timeout in milliseconds and count of trailing release watches. Results use one bit per slot. |
| REVOKE_DESCENDANTS | Call 26 takes a retained endpoint. It leaves that endpoint usable and invalidates its descendants. |

## Following one delegation

In the [lifetime exercise](../../user/exercise/lifetime.odin), the parent mints one endpoint and duplicates it twice. It keeps both copies and passes one to each worker through init. Init briefly accepts a copy, installs a further copy in the child and closes its temporary handle. The tree below shows the remaining live handles.

```mermaid
flowchart TD
    R["Parent · root"] --> L["Parent · left"]
    R --> B["Parent · right"]
    L --> A["Worker A · queued call"]
    B --> C["Worker B · same method"]
```

- Calling `rt.revoke_descendants(left)` wakes worker A with CLOSED. The parent keeps `left` and can delegate it again. Worker B can still call the same method. Any request already accepted by the server still needs a reply.
- Closing `left` without revoking it would attach worker A's copy to `root`. This is also why init can drop its temporary handle without losing the parent's ability to revoke.
- A release watch on `right` reports ready after worker B drops its last copy. A watch on `root` still sees the parent's own `left` and `right` copies. A watch is ready whenever its branch has no descendants, including before the first grant.
- The server can use `rt.revoke(op)` to invalidate every grant to that method and clear its readiness. This also reaches independently minted roots.

The [two-object experiment](../code/abi.md#one-grant-for-one-object) uses separate methods for independent sessions. It checks that a copy can exercise only the bound rights, including when its holder knows a sibling's method. This works with the existing ABI.
