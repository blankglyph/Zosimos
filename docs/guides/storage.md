# Using storage in Zosimos

## Pick a boot mode

Use [the graphical kit](getting-started.md) or `make run-mvp` for a persistent Q35 session. The kit keeps its data next to `run.py`. The source launcher uses `.zosimos-mvp-paired/` by default. Both start with a 16 MiB Virtio disk containing `@downloads/greet.pkg`. Switching between Vulkan and GTK after shutdown preserves your files.

The Bochs development grid (`make run-display`) provisions its own 16 MiB disk in `.zosimos-grid/`. For offline imports and exports, pass the directory containing the intended `mounts.json` to `tools/storage.py --folder`. The launcher holds the workspace lock until QEMU exits.

Save to `@home`, `@projects`, `@documents`, `@downloads` or `@archive`. Only `@temporary` is volatile. Wait for durable confirmation and the prompt before closing the VM. Reuse the same command to reopen your files. If the disk is missing, restore the stopped workspace from backup. Provisioning never replaces a missing bound disk.

In a main graphical terminal, finish active jobs in both windows before typing `reboot` or `shutdown`. Both commands wait for storage. A busy job, a failed flush or a timeout leaves the guest running. Check `ps` and `storage` before trying again. Files in `@temporary` disappear on reboot.

If `storage` shows `restart limit reached`, that provider is unavailable for the rest of this boot. Save any remaining drafts to a working persistent volume and check for durable confirmation. If only the dedicated `@temporary` provider has [permanently exited](../design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement), the shell reports its loss and can still reboot or shut down. A fresh boot starts temporary storage empty. A stalled provider or a missing disk barrier still blocks both commands.

`make run`, `make run-volatile-display` and `make run-virtio-grid` give you two independent RAM providers. Five standard collections share one. `@temporary` uses the other. Both start empty on every boot.

For separate serial storage diagnostics, use the following host commands from the repository root.

```sh
make storage-init
make storage-run
```

`storage-init` creates a private data workspace in `.zosimos-data/` and refuses to replace existing images. Run it once. `storage-run` builds the boot programs and launches QEMU with that workspace. Stop QEMU with Ctrl+C after the prompt returns. Then run `make storage-run` again to use the same files. `make clean` clears build products and leaves this workspace alone.

Keep a backup of the entire stopped workspace, including `mounts.json`. The format is experimental. The boot and testing tools use regular image files only. Keep physical drives out of the QEMU configuration.

## Upgrade an existing workspace

If startup reports a legacy volume, stop QEMU and back up the complete workspace. The new format reserves blocks 42 and 43 for redundant roots. The old format could already have user data there. The upgrade copies every live object into a **new directory** and publishes its inventory only after verifying all volumes. The original images stay unchanged.

For the graphical grid, run these commands from the repository root. Use a new private destination outside the source tree. Continue with the second command only if the first succeeds.

```sh
python3 tools/storage.py --folder .zosimos-grid upgrade ../zosimos-grid-protected
make run-display GRID_FOLDER=../zosimos-grid-protected
```

Keep using that `GRID_FOLDER` and pass the same folder to `tools/storage.py --folder` for imports and exports. For the serial setup, substitute `.zosimos-data` as the source, choose a separate destination and pass it to `make storage-run STORAGE_FOLDER=...`. The old and new workspaces have identical volume and installation identities. Keep the old copy offline.

The copy preserves bindings, documents, private builds, registrations and revisions. Images grow by up to two 4 KiB blocks within the 64 MiB limit. At that limit, live extents must fit after compaction. An incomplete migration, missing volume, ambiguous legacy root, invalid latest bank or damaged payload stops the upgrade. Keep the original and restore a known-good backup if needed. An unsuccessful destination is incomplete. Choose a fresh destination on retry.

## Work in the shell

```text
collections
storage
cd @projects
mkdir Zosimos
cd Zosimos
pwd
write README.md "Day one"
info README.md
edit README.md
```

The editor opens at the start of `Day one`. Press **End**, type ` complete` and press **Ctrl+S**. Wait for `saved revision 2 (durable)` on disk. A RAM volume reports `volatile`. Use `help edit` for the keys.

- **Arrows**, **Home** and **End** move the caret. Type to insert. **Enter** splits the line. **Backspace** at the beginning or **Delete** at the end joins neighboring lines.
- **Ctrl+S** saves and exits if you make no further edits. For a new file this saves even an empty draft. With an unchanged existing file it exits without writing. Lines such as `.save` are ordinary document text.
- **Ctrl+Shift+S** or **Ctrl+K** opens **Save As**. Press Enter to use the suggested name, type a new path to replace it, or use the arrows to edit the suggestion. Enter spaces literally. Esc returns to your draft. A successful save creates a new document. On serial use Ctrl+K.
- **Ctrl+R** reloads the latest revision. **Ctrl+Q** quits without saving. With unsaved changes press the same shortcut twice to confirm. Until the first save, a new name has no stored revision. Quitting leaves it absent.

**You can keep editing while a save runs.** The save includes the text you had when you requested it. If you keep editing, the editor stays open. After a successful Save As you’re editing the new copy. When you see `New edits unsaved`, press **Ctrl+S** again to save those changes. If you make no further edits, a successful save returns you to the shell.

If the editor shows `Checking save...`, you can keep typing. It checks the original operation after a lost reply.

- **`Not saved. ^S to retry.`** Press **Ctrl+S** to submit the current draft when you're ready.
- **`Save unknown` or `Copy unknown`** The save may have succeeded. When you see `^S Check`, press **Ctrl+S** to check again without writing. You can keep typing. Each check takes up to three seconds while storage responds. A confirmed check leaves the editor open. Save any newer edits separately.
- **`^K Save As`** Choose another working volume if storage stays unavailable. If only Save As appears, this editor cannot check the result. A cancelled picker or a destination that refuses to start the save leaves an existing check available. Starting a new copy can replace the evidence for the earlier check. Inspect the earlier destination separately.
- **`saved revision 2 (durable)`** confirms that revision. If a relative path then reports `Directory or provider unavailable`, the storage service may have restarted. The shell needs you to select the folder again. For example, use `read @projects/Zosimos/README.md` to check the file and `cd @projects/Zosimos` to resume working there.

Wait for the save to finish before saving again, reloading or quitting. On the grid **Ctrl+C** stops the editor immediately. An accepted save may still finish.

If the shell says `Draft kept`, type `edit` in that same shell. After a fault, press **Ctrl+]** first to restore focus. If storage is back, the shell can check an interrupted save again. `Prior save durable` confirms the earlier save. The recovered text may include later edits. **Ctrl+S** asks for a new name, so you can keep both versions.

**Confirming Ctrl+Q discards the draft and its save information.** To forget a kept draft without opening it, use `edit discard draft`. Neither action undoes a save already on disk.

The [recovery copy](../design/decisions.md#079--keep-a-private-recovery-copy-in-each-terminal) is in memory only. Resolve it before starting another editor in the same terminal, leaving its workspace or running `shutdown` or `reboot`. A host reset loses it.

A conflicting save leaves your draft open. If another terminal claimed a new name, your editor cannot reload or overwrite that file. Inspect the competing revision with `read` in another terminal before deciding whether to reload an existing document. For a full volume, free space there and retry **Ctrl+S**. If you need to keep both versions, use [Save As](../manual/13-shell-and-commands.md#138-the-editor). It refuses occupied names. A failed reload leaves your draft intact.

If a save was uncertain and reopening the file gives `provider unavailable`, run `storage`. Check whether another writable collection is on a different volume. Keep your draft open and use **Ctrl+K** to save a new copy there if possible. The original save may already have succeeded. Check its contents before retrying.

If `info` shows the expected revision but `read` reports `storage I/O error`, the file contents are still unconfirmed. Keep your draft and check the contents before retrying a save. If `shutdown` or `reboot` reports `Flush failed. Check storage and retry.`, the guest is still running.

A failed mount can leave a volume offline for the rest of the session. If `shutdown` or `reboot` reports `Storage unavailable. Check and retry.`, the guest has refused the request. Retrying the power command does not remount the volume. A host reset loses drafts and temporary files.

If you see `damaged volume`, the provider could not verify the data. Even a failed read during startup can cause this warning. The volume becomes read-only. You can still open verified documents if the drive responds. Use `storage` to check which bindings share the affected volume. If you have an open draft, press **Ctrl+K** and choose a location on another writable volume. Check the affected volume offline before using it again.

If the original folder is gone, type an explicit path you can write, such as `@projects/rescued.txt`. In a workspace use one of its own writable bindings. On the persistent grid `@temporary/rescued.txt` is a **volatile** copy. Move important work to durable storage before rebooting. If a save result is unknown, inspect that path separately. A successful copy elsewhere leaves the first outcome uncertain.

The editor supports [4 KiB of text](../manual/13-shell-and-commands.md#138-the-editor), including LF or CRLF line endings, with up to 256 printable ASCII characters per line. It preserves existing endings and adds no automatic final newline. An oversized line or document, a tab or an unsupported byte prevents editing. The original stays intact.

```text
ls
read README.md
copy README.md @documents/
move README.md NOTES.md
bind @repo @projects/Zosimos
workspace @repo
read @project/NOTES.md
ls @documents
exit
```

`ls @documents` in the workspace should report `not found`. This shell can see only `@project` and names it binds within its grants. `exit` returns to the parent. For a build workspace, launch `workspace @repo @documents @downloads @temporary` from the parent. The child sees `@project`, read-only `@source`, `@output` and `@temporary` in that order. Each grant controls one route to its contents. Choose disjoint directories if the input must stay read-only through every route.

The parent retains its own working collection and up to six local aliases. The default shell starts at `@home`. It understands `.`, `..` and `/` between components. Going above a binding or starting a path with `/` fails. A leading `@` selects a binding. Use `./@name` to address a local file beginning with `@`.

If another terminal renames your project, `pwd` shows its current name. Relative commands and Tab completion stay in that project. If someone reuses the old name, an explicit path such as `@home/work/note` follows the name to the replacement. If your directory was removed or the provider restarted, use `collections`, inspect a binding with `ls @home` or `ls @project` in a workspace, then select the intended directory with `cd`. See [how the shell retains its directory](../design/decisions.md#069--keep-the-working-directory-by-grant).

- `collections` lists starting points. `storage` adds persistence, transport, volume ID, free and total 4 KiB blocks, and recovery status. Several lines may describe one volume. Free space includes all unused data blocks, which can be fragmented.
- [`stage NAME`](local-applications.md#stage-a-private-copy) checks a package and seals a private copy on the persistent home volume. Only the main shell has this grant.
- [`install NAME [--replace]`](local-applications.md#install-and-check-a-build) checks and registers a personal application. Both forms ask for confirmation when replacing a build. `apps` shows active builds. `apps --prune` frees unused private seals while retaining live and rollback copies.
- `open NAME with files` passes one read-only document to the bundled reader. Use [`open NAME with appcheck`](local-applications.md#check-a-package-in-the-guest) to validate a local package. A path used as an ordinary application argument conveys no access.
- `info NAME` shows identity, revision and byte length. `write NAME "text"` replaces the document in one save. Wait for `durable` on a data volume. `volatile` means the contents disappear if that provider stops.
- `copy SOURCE DEST` creates a new document or tree. A trailing slash selects an existing directory and keeps the original name. Copies stream one file at a time and refuse to overwrite. A failed staging write leaves no placeholder for that document. A tree can still be partially copied. Inspect the destination after a stop or an uncertain result.
- `move OLD NEW` moves a document between folders on the same volume in one step. It keeps the document ID. An editor that already has the document open will save to the new location. The target name must be free. If the result is uncertain, check both paths with `ls` and `info` before retrying. See [recovery tests](../../tools/test_grid.py#L2433).
- Across volumes, `move` copies and verifies the document, then keeps the source. Inspect the destination and its durability before using `remove OLD`. A directory can be renamed within its parent. Use `copy` or offline migration to transfer a tree. `remove` accepts files and empty directories.
- If a save reports an uncertain outcome, reopen the file and check `info` and the contents before another write. A disconnected session must be reopened with fresh authority.

## Choose drives and placement

For an initially empty workspace, `make storage-init DRIVES="hdd ssd nvme-ssd"` provisions three QEMU images. Supply one to three of `virtio`, `hdd`, `ssd` and `nvme-ssd`. SATA profiles use AHCI. The virtio profile has unknown media. Each image defaults to 16 MiB. All profiles support `make storage-run`.

Initial work placement covers `@home`, `@documents`, `@projects` and `@downloads`. It prefers NVMe SSD, SATA SSD, HDD, then unknown. Bulk placement covers `@archive` and prefers HDD, NVMe SSD, SATA SSD, then unknown. `@temporary` remains in RAM. Equal ranks use the lowest persistent volume ID. A missing volume leaves its collections unavailable.

To override the order on first creation, put the following example in `policy.json`. Include each class exactly once in any order you override. An optional pin selects a zero-based position in the creation command. The tool saves the corresponding volume ID.

```json
{
  "work": ["ssd", "nvme-ssd", "hdd", "unknown"],
  "bulk": ["hdd", "ssd", "nvme-ssd", "unknown"],
  "pin": {"bulk": 0}
}
```

```sh
python3 tools/storage.py --policy policy.json create hdd ssd nvme-ssd
python3 tools/storage.py status
```

Placement only assigns new bindings. Changing preferences or enumeration order leaves existing assignments alone.

## Exchange files and migrate offline

Stop QEMU first. The host tool holds an exclusive workspace lock across the VM lifetime or an offline operation. Use new output names. Imports reject symlinks and special files. A partial import can leave completed entries. The following example assumes `@projects/kernel-src` and the host output directory do not exist.

```sh
python3 tools/storage.py import kernel @projects/kernel-src
python3 tools/storage.py export @projects/kernel-src build/exported-kernel
python3 tools/volume.py check .zosimos-data/volume-0.img
python3 tools/volume.py list .zosimos-data/volume-0.img
```

For migration, look up the **numeric ID** of another volume with `python3 tools/storage.py status`. Substitute it for `TARGET_ID` below. Its `projects` collection must be empty.

```sh
python3 tools/storage.py migrate @projects TARGET_ID
```

A journal in `mounts.json` identifies the source, generation and target. Boot and other migrations are blocked while it exists. If interrupted, check `status`. If a job is pending, repeat the same command. The tool rechecks existing copies, publishes the new binding only after verification, and retains the original tree. Migrated files get new object IDs on the destination and fresh revision numbers. Old references require new authorization. There is no automatic deletion of the original.

See the [storage reference](../code/storage.md) and [storage tests](../manual/16-testing.md#164-storage-scenarios) for details.
