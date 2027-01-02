# Using storage in Zosimos

## Pick a boot mode

A **collection** is a directory the shell has permission to use. A **volume** holds the data behind one or more collections. The same path can refer to a disk on one boot profile and RAM on another. The guest command `storage` shows the current bindings and whether each provider is available.

| Launch | Where the five standard collections live | Host location |
|---|---|---|
| [Published kit](getting-started.md#start-from-the-image-kit) | Virtio disk | Beside `run.py` |
| `make run-mvp` | Virtio disk | `.zosimos-mvp-paired/` |
| `make run-display` | Separate Virtio disk on the Bochs grid | `.zosimos-grid/` |
| `make storage-run` | One to three provisioned data disks | `.zosimos-data/` |
| `make run`, `make run-volatile-display`, `make run-virtio-grid` | RAM | None |

The five collections are `@home`, `@documents`, `@projects`, `@downloads` and `@archive`. A separate RAM provider serves `@temporary`. A **volatile** save lasts only as long as its provider. A **durable** save means the disk provider completed its [publication and flush sequence](../manual/14-storage.md#146-saving-durability-and-recovery). Backups still matter.

On a graphical boot, finish active jobs in both terminals, close an open window application and use `reboot` or `shutdown` in a main shell. A busy job, a failed flush or a timeout leaves the guest running. Check `ps` and `storage`. If a provider reaches its restart limit, save remaining drafts to a working disk. Only [confirmed retirement of the temporary provider](../design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement) allows power changes without its reply. A disk that was in use must confirm its last writes. A disk that never started has nothing to confirm. If `@temporary` then holds anything, Zosimos [asks before it is lost](getting-started.md#shut-down-without-a-disk).

## Workspace files and recovery

Keep the whole stopped workspace together and back it up before changing builds. A **host workspace** here means a directory containing VM files. The guest’s [`workspace` command](../manual/13-shell-and-commands.md#139-workspace-shells) instead opens a shell with a restricted set of directories.

**Published v0.1.0.** Use the launcher supplied with the ZIP. Every extraction starts with the same volume ID. Mixing a boot image and data disk from different copies can silently reopen older work. To carry on with that workspace in the current source, [record it once](../manual/14-storage.md#recording-an-older-workspace).

**Current source and kits built from it.** The [launcher](../../tools/pairing.py) checks which host file backs the virtual drive. A copy can contain exactly the same document bytes and volume ID while being a different file.

| File | Purpose |
|---|---|
| `mounts.json` | Names the images and records volume IDs, collection bindings, assigned drive serials and disk sizes. In a kit it also says how to prepare the `boot.img` from its ZIP for this workspace. |
| `pairing.json` | Records host file identities, also its own, and session state. After successful close it also records size and modification time. |
| `volume-0.img` and any additional volumes | Hold guest files, metadata and installed builds. |
| `boot.img` in a graphical kit | Contains the OS and the drive information the guest expects. |

Source provisioning records new disks. A newly unpacked kit is [set up at its first use](#set-up-back-up-and-repair-a-kit). Later launches require a matching file and a clean close. Renaming a directory on the same filesystem can preserve that identity. Copying a used workspace, restoring a backup, replacing an image, editing it externally or interrupting the launcher can leave a disk offline. The host filesystem must provide a file identity the launcher supports.

If a disk is unrecognized, preserve the original files and the launcher message. Avoid editing the JSON records or reinitializing the directory. A record that was replaced or restored no longer opens a disk by itself. Once the VM has stopped, the current tools allow inspection and export with a warning if the volume and binding are readable. Use the actual folder and an unused output name.

```sh
python3 tools/storage.py --folder .zosimos-mvp-paired status
python3 tools/storage.py --folder .zosimos-mvp-paired export @projects ./recovered-projects
```

Confirm that the exported files are the versions you want. A readable copy may be older. Import and migration require recognition of the disks they use. To keep working in the desktop instead, type `storage use`. It describes the disk and, after your `yes`, [uses that file for this boot](../manual/14-storage.md#choosing-an-unrecognized-disk). Saves then change it, so back up the folder first if you are unsure which copy it is. The next start asks again. To make that disk the workspace’s own, type [`storage keep`](../manual/14-storage.md#keeping-a-chosen-disk) and shut down from Zosimos.

**A workspace from an older version** starts without its disk, because that version kept no `pairing.json`. The launcher prints a `record` command with your folder in it. Close Zosimos, run the command and compare what it shows with what you expect. After `yes` the workspace opens as before, in the same folder. See [what it checks and what to do if it refuses](../manual/14-storage.md#recording-an-older-workspace).

### Set up, back up and repair a kit

This applies to kits built from current source with `make mvp-image`. Copies of the published v0.1.0 ZIP keep sharing one identity.

**Set up.** Unpack the ZIP into a new empty folder and start it. The first start or import gives this copy its own identity and prints `This new workspace is set up.` Nothing asks you anything. If it is interrupted, start or import again and it continues with the same identity. It needs about 90 MB of free space for a moment.

**Back up.** Shut Zosimos down and copy the **whole folder**.

**Restore.** Shut Zosimos down first and **keep a copy of the present folder**. A restore overwrites its files, and Zosimos cannot bring back work that is only there. Put the whole backup in its place or copy it over the folder. Either way the disk starts offline and unchanged, because it may be older than what you had. Type `storage use` to open it for this boot. If it is the right one, type [`storage keep`](../manual/14-storage.md#keeping-a-chosen-disk) and shut down. It opens by itself from then on.

- **A backup also contains the launcher of its time.** One from an earlier development build may open the restored disk without asking. If you updated the kit since the backup, replace these files with the ones from the newest ZIP *before* you start: `run.py`, `interactive.py`, `pairing.py`, `provision.py`, `release.py` and `presenter-interactive`. Keep `boot.img`, `volume-0.img`, `mounts.json` and `pairing.json` from the backup. With the source checkout, start the folder with `make run-mvp MVP_FOLDER=FOLDER` instead.
- **Serial, grid and Bochs workspaces cannot ask.** Their restored disk stays offline. Copy the documents out with `export`, as shown above, and import them into a new workspace.
- **Undoing a wrong restore asks too**, once you opened the wrong backup with `storage use`. Put the copy you kept back the same way, check it and keep it. Anything you saved on the wrong backup is then gone, so export it first if you need it.
- **Two restores ask nothing.** One is a backup that is still the latest state, because no session used the workspace since. The other is putting back only `volume-0.img` exactly as it was last recorded, because that is the disk this workspace knows. Anything you saved on it after `storage use` without `storage keep` is then gone.
- **Rolling back more than the folder goes unnoticed.** A snapshot of the whole file system, partition or computer also brings back every file identity. Zosimos then opens the older state as if nothing had happened.

Copy a folder before its first start only if you want a second, independent installation. A copy made later is the same installation twice.

**Repair the boot image.** If startup reports the recovery copy or C2, take `boot.img` from **the exact ZIP this workspace came from** and put it in the folder. Keep every other file. The next start prints `It is prepared for this workspace again.` and your documents and apps are as before.

| The launcher says | What to do |
|---|---|
| `there is not enough free space` | Free some space and start again. |
| `mixes the unused disk of a kit with other records`, `boot.img is not the one this kit shipped with`, `the files of this unfinished new workspace changed` | If you never saved anything there, unpack the ZIP into a new empty folder. Otherwise restore the whole folder from one backup. |
| `all its copies share one identity` | This unused kit is from an earlier development build. Use a newer one. |
| `boot.img does not belong to this workspace` | It is from another workspace or another ZIP. Your disk stays offline and unchanged. Put the right one back. |
| `belongs to another Zosimos installation` | Put this workspace’s own disk back. |
| `the workspace record was restored or copied`, `the workspace record is from an earlier version`, `nobody has confirmed it since the workspace record was restored or replaced` | Nothing is damaged. Check the disk with `storage use`, then keep it. |
| `was not unlocked, because the workspace record could not be renewed` | The folder is full or write-protected. The disk was not changed. Solve that and type `storage use` again. |
| `the workspace record changed during the session` | Something replaced the workspace’s files while Zosimos was running. Check the disk with `storage use` at the next start. |

**Only the disk file is left.** `volume-0.img` alone opens in no other copy of the kit. From the source checkout you can still copy its documents out. This never changes the file.

```sh
python3 tools/storage.py --disk volume-0.img export @projects ./recovered-projects
```

Repeat it for `@home`, `@documents`, `@downloads` and `@archive`. Installed apps are not exported. Install them again from their packages.

Keep workspaces on ext4, XFS or Btrfs. On other file systems a kit still gets its own identity, but its disk stays offline. On FAT, a power cut during the first start can mean unpacking the ZIP again.

### Recover documents when `apps` fails

If `apps` lists **Needs newer Zosimos**, the current development guest can still save documents and run supported commands on a healthy volume. Use a version that understands that build to manage installations again. Keep the package files and the matching launcher with your backup.

If `apps` reports **damaged volume**, or the current offline verifier reports `conflicting build ownership`, preserve the workspace. Two installations may claim the same package as a current or previous build. **Avoid pruning with an older guest.** It can discard a genuine rollback package on a disk with this conflict. The [current recovery checks](../manual/14-storage.md#recovering-installed-applications) refuse writes on the affected volume.

1. Use `storage` to identify the affected collections. Save open drafts to a separate writable disk if available. Anything in `@temporary` will disappear when the guest stops.
2. After shutting down, keep a copy of the entire workspace. Use the [export command](#workspace-files-and-recovery) on intact documents or folders. If a folder contains a damaged file, export its healthy files individually. For example, to recover just `@projects/note` from a stopped source workspace, use an unused destination name.

   ```sh
   python3 tools/storage.py --folder .zosimos-mvp-paired export @projects/note ./recovered-note
   ```

3. Check the exported contents before restoring a known good workspace or importing the files into a fresh one. Exports contain ordinary documents only. Keep the original disk until you have verified your work and reinstalled any missing applications.

### Serial storage

For persistent serial diagnostics, `make storage-init` provisions the default directory once. It refuses to overwrite existing images. The serial shell lacks guest power controls. With the default `make storage-run`, Ctrl+C can interrupt the launcher and leave the workspace marked in use.

To let QEMU exit normally from the host terminal, enable its terminal multiplexer when starting the VM. This command keeps the PC profile and replaces the separate serial and monitor settings with `-nographic`.

```sh
make storage-run 'QEMU_FLAGS=-machine pc -cpu qemu64,+nx -accel tcg -smp 1 -m 256M -bios $(OVMF) -nographic -no-reboot -net none'
```

Wait for durable confirmation and the prompt. Press **Ctrl+A**, release it, then press **x**. This exits QEMU without a guest shutdown, so only use it when writes have finished. Run the same launch command to reopen the disk. For ordinary persistent work the graphical shell provides a guest shutdown with storage checks.

## Convert a workspace from before v0.1.0

**You probably don’t need this.** Every published version uses the current disk format. A workspace from v0.1.0 only has to be [recorded](../manual/14-storage.md#recording-an-older-workspace). Only development versions from before the first release wrote an older format. The launcher and the storage tools then say `the disk format from before v0.1.0`, the desktop says `older format`, and the disk stays offline and unchanged.

This version recognizes such a disk but no longer converts it. The source includes the [original v0.1.0 tools](../../tools/v0.1.0-tools.tar.xz), which make a converted copy in a new folder. You need no network, second checkout or Git history. The example uses the graphical workspace `.zosimos-grid`. Run every step from the repository root, and go on only if the one before it worked.

**1. Check the disk.** Shut Zosimos down first. This command changes nothing here. It has to answer that the disk has `the disk format from before v0.1.0`. If it says that the disk is in use, a VM is still running. After any other answer, stop and [follow that one](../manual/14-storage.md#recording-an-older-workspace).

```sh
python3 tools/storage.py --folder .zosimos-grid record
```

**2. Keep the whole original.** Conversion only reads it, but a second copy also protects it from a mistake.

```sh
cp -a .zosimos-grid ../zosimos-grid-original
```

**3. Unpack the v0.1.0 tools** outside the source tree. The first line has to end with `OK`.

```sh
echo "b8a2fb40463589b955a9d2f13d49d37420fcd992ab7aa022eeca242ed4412ac0  tools/v0.1.0-tools.tar.xz" | sha256sum --check
mkdir ../zosimos-v0.1.0
tar -xJf tools/v0.1.0-tools.tar.xz -C ../zosimos-v0.1.0
```

**4. Convert into a new folder.** The name must not exist yet. The command prints nothing when it succeeds.

```sh
python3 ../zosimos-v0.1.0/tools/storage.py --folder .zosimos-grid upgrade ../zosimos-grid-converted
```

**5. Check the copy.** The first command reads every document and app on the disk and lists the documents. The second prints nothing if the original is unchanged.

```sh
python3 tools/volume.py list ../zosimos-grid-converted/volume-0.img
diff -r .zosimos-grid ../zosimos-grid-original
```

**6. Record the new workspace.** Compare what it shows with what you expect, then type `yes`.

```sh
python3 tools/storage.py --folder ../zosimos-grid-converted record
```

**7. Start it.** Open a few documents and apps. Keep the original until you are sure.

```sh
make run-display GRID_FOLDER=../zosimos-grid-converted
```

Use this folder from now on, also with `--folder` for imports and exports. For a serial workspace replace `zosimos-grid` with `zosimos-data` throughout, check each `volume-N.img` in step 5 and start it with `make storage-run STORAGE_FOLDER=../zosimos-data-converted`. The graphical setup accepts one disk.

**What the copy keeps.** All collections and preferences, documents with their revisions, installed apps with their previous build, and private builds. Running an app requires [a matching native ABI](abi-migration.md) and supported [package requests](../manual/14-storage.md#recovering-installed-applications). Each disk grows by two 4 KiB blocks, up to 64 MiB. The copy is a workspace of its own. Later changes in one don’t reach the other.

### If the conversion fails

The original is only read. One unsuitable disk stops the whole conversion, and nothing is skipped or repaired. An unfinished copy has no `mounts.json`, so it can’t be recorded. Don’t start it either. In a folder without any disk, `make run-display` would create an empty workspace. Leave the unfinished folder aside, solve the problem and repeat step 4 with **another new name**. This is also the way to continue after Ctrl+C, a crash or a power cut.

| The v0.1.0 command says | What to do |
|---|---|
| `upgrade requires a new destination folder` | The name in step 4 is taken. Choose another. |
| `invalid legacy root` | A disk already has the current format, was cut or enlarged, or is damaged at the start. Step 1 names the disks with the old format. |
| `unknown or ambiguous legacy volume`, `missing legacy generation`, `damaged latest legacy index` | The latest state can’t be established. An older one is never used instead. Restore a backup. |
| `damaged data` | A document or app is damaged. Restore a backup of the whole workspace. |
| `volume identity mismatch` | A disk belongs to another workspace, or two were swapped. Put the original disk back. |
| `finish migration with the original tools first` | A collection was being moved between disks. Only the version that started the move can finish it. |
| `no room for protected metadata` | A 64 MiB disk is completely full. Remove something with the version that wrote it. |
| `No such file or directory` | A disk, the workspace or the parent of the new folder is missing. Check the names. |
| `No space left on device` | Free some space on the computer. |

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

The editor opens at the start of `Day one`. Press **End**, type ` complete` and press **Ctrl+S**. Wait for `Saved r2 durable.` and press **Ctrl+Q** when finished. A RAM volume reports `volatile`. Use `help edit` for the keys.

- **Arrows**, **Home** and **End** move the caret. Type to insert. **Enter** splits the line. **Backspace** at the beginning or **Delete** at the end joins neighboring lines.
- **Ctrl+S** saves and keeps the editor open. It saves a new file even when empty and skips the write for an unchanged existing file. Lines such as `.save` are ordinary document text.
- **Ctrl+Shift+S** or **Ctrl+K** opens **Save As**. Press Enter to use the suggested name, type a new path to replace it, or use the arrows to edit the suggestion. Enter spaces literally. Esc returns to your draft. A successful save creates a new document. On serial use Ctrl+K.
- **Ctrl+R** reloads the latest revision. **Ctrl+Q** quits a clean document. For an unsaved draft, choose **Ctrl+S** to save and quit, **Ctrl+Q** again to discard, or **Esc** to cancel. Until the first save, a new name has no stored revision. Quitting leaves it absent.

**You can keep editing while a save runs.** The save includes the text you had when you requested it. If you keep editing, the editor stays open. After a successful Save As you’re editing the new copy. When you see `Unsaved edits`, press **Ctrl+S** again to save those changes. During Save and quit, Esc or another edit cancels the exit while the save continues.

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

A failed mount can leave a volume offline for the rest of the session. If `shutdown` or `reboot` reports `Storage unavailable. Check and retry.`, a disk was in use and no longer answers, so the guest has refused the request. Retrying the power command does not remount the volume. `Could not check @temporary. Try again.` means that Zosimos could not tell what would be lost, so it stays on. Check the folder with `ls @temporary`, then retry. A host reset loses drafts and temporary files.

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
- `move OLD NEW` moves a document between folders on the same volume in one step. It keeps the document ID. An editor that already has the document open will save to the new location. The target name must be free. If the result is uncertain, check both paths with `ls` and `info` before retrying. See [recovery tests](../../tools/test_grid.py#L2554).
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

### Move a collection to another disk

A workspace with several disks can keep a collection on a different one. Look up the **numeric ID** of that disk with `python3 tools/storage.py status` and use it for `TARGET_ID`. Its `projects` collection must be empty.

```sh
python3 tools/storage.py migrate @projects TARGET_ID
```

The tool builds the target disk again in a new file with the collection added, checks all of it and then switches to it in one step. Everything else on that disk stays as it was. The original documents also stay where they were, and nothing deletes them.

**If it is interrupted,** by Ctrl+C, a crash or a power cut, nothing is lost. You can start the workspace and go on working. To move the collection after all, run the same command again. It includes whatever you saved in between. If the move was already done, it says `already uses this disk` and changes nothing. Nothing resumes by itself.

| What to expect | Why |
|---|---|
| The disk’s file has a new name afterwards, for example `volume-2.img` instead of `volume-1.img` | The old file is replaced, not changed. Use the name that the command prints in scripts of your own. |
| It needs free space for one more disk file, at most 64 MiB | If space runs out, the command stops and nothing has moved. |
| An unused `volume-N.img` can stay after an interruption | The next move removes it if nobody changed it. The command names it, and you can delete it yourself. A killed command can also leave a small `tmp` file, which you can delete while no Zosimos command is running. |
| Moving the collection back is refused | Its originals are still on the first disk. To look at them, use `python3 tools/storage.py export @projects NEW_FOLDER --volume ID` with that disk’s ID. |
| The moved files start again at revision 1 | They are new objects on the other disk. An application that was given one of them has to ask again. |

**A move that v0.1.0 left unfinished** blocks the start until you finish it. [Record](../manual/14-storage.md#recording-an-older-workspace) the disks first, then run the command that the message prints. What v0.1.0 already copied is kept. If the two disks hold different versions of a document, or the target has documents of its own, the command changes nothing. It prints how to export both sides, so you can compare them and import what you want into a new workspace. Exporting also works while the old move is unfinished.

See the [storage reference](../code/storage.md) and [storage tests](../manual/16-testing.md#164-storage-scenarios) for details.
