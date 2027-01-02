# 34 · Software installation and updates

[Design by topic](../README.md) › [G · Lifecycle and operations](README.md) · Previous: [33 · Configuration and settings](33-configuration-and-settings.md) · Next: [35 · Logging, tracing and debugging](35-logging-tracing-and-debugging.md)

**Status: Partial.** A user can check, install, replace, run and remove a personal application from a local file. Repository installs and voluntary OS updates are long-term requirements. Neither runs in the guest yet.

## Overview

A package manager installs, updates and removes software. It tracks:

- What is installed and which version.
- Where it came from, and who published it.
- What it needs and what it may access.

An *atomic update* leaves either the old version or the new one after an interruption. *Rollback* lets someone return to an earlier version after a successful update. The current installer retains one previous build. The owner can restore it offline with fresh approval.

## Intended experience

**Installing an editor.** Open a native package file offline, or search a repository and choose a publisher and build from the terminal. Both paths lead to a managed installation. Losing the file or access to the repository should leave the editor usable and removable. A repository listing an editor with the same name cannot take over an existing copy.

**Keeping two versions in v0.2.0.** Find both through [`@applications`](../../decisions.md#local-installations-in-v020), even after deleting the downloaded files. Make one the default and start the other by choice. Update or remove one without changing the other. This [release exercise](../../../manual/18-roadmap-and-limits.md#application-versions-exercise) is pending.

**Undoing an editor update.** After an update breaks export, choose [Restore previous version](../../decisions.md#182--restore-the-previous-application-build-offline) offline. Check both versions and their access, then approve the change. Finish work in any running instance. The next launch uses the restored build. The outgoing version remains available to switch back. A project pinned to a separate installation keeps its selected version.

**Postponing an OS update.** If a new editor version needs a newer OS, the user can keep the current editor and system. They can still shut down normally and reopen their work offline. Even an urgent security notice leaves the choice to the person responsible for the machine.

## How it works

**The personal installation pipeline.** The [local applications guide](../../../guides/local-applications.md) walks through each step separately. The standalone check and stage commands are optional. `install PATH` verifies and stages the selected package itself.

```mermaid
flowchart LR
    subgraph HOST["On the host"]
        m["app.toml and<br/>a static ELF"] --> b["tools/application.py"] --> pkg["Package file"]
    end
    subgraph GUEST["In Zosimos"]
        imp["Imported document"] --> chk["open with appcheck<br/>verify only"]
        imp --> stg["stage<br/>seal only"]
        imp --> ins["install<br/>verify, seal and register"]
        ins --> run["Run by name"]
        ins --> rem["Remove:<br/>apps --remove"]
    end
    pkg --> imp
```

1. **Build on the host.** [`tools/application.py`](../../../../tools/application.py) turns an [`app.toml`](../../../../examples/greet/app.toml) manifest and a static ELF into one package file.
2. **Import.** Copy the package into the guest as an ordinary document. Importing grants it nothing.
3. **Check.** `open PATH with appcheck` validates the manifest and executable in an isolated worker without running it.
4. **Stage.** `stage PATH` copies the verified bytes into a private, immutable *seal* on the home volume, outside every folder. The copy is checked against the package's SHA-256 before it is committed.
5. **Install.** `install PATH` publishes one complete registration in a single storage commit. The record holds the application and installation UUIDs, command, ABI, requested rights, the active build's digest and the previous build's digest.
6. **Replace.** If the package would replace a different build, the shell shows both fingerprints and the requested access, then requires a fresh `yes` bound to that exact build ([ADR 075](../../decisions.md#075--bind-update-approval-to-the-exact-build)).
7. **Run.** Typing the command, or choosing a window application from the desktop prompt, starts a private loader that leases the current build and streams verified pages to init. A running process keeps its exact build even if the user updates the command meanwhile.
8. **Remove.** `apps --remove COMMAND` removes the registration and only its unreferenced builds. User documents, including the imported package, stay. `apps --prune` reclaims unreachable seals.

**Installing over an existing copy.** `install PATH` decides what to do as shown below. The first installation of a [window application](../../../guides/local-applications.md#open-field-beside-two-terminals) also shows its requested access and needs a `yes`.

```mermaid
flowchart TD
    a["install PATH"] --> v{"Package valid, and its command<br/>not taken by the shell, the boot<br/>index or another application?"}
    v -->|no| rej["Refuse with a reason"]
    v -->|yes| b{"This application<br/>already installed?"}
    b -->|no| new["First install:<br/>publish a new registration"]
    b -->|yes| c{"Exactly the same build?"}
    c -->|yes| same["Verified retry:<br/>nothing changes"]
    c -->|no| d["Show the installed revision,<br/>both fingerprints, both commands<br/>and the requested access"]
    d --> e{"User types yes,<br/>then Enter?"}
    e -->|yes| rep["Replace in one commit,<br/>keep the previous build for rollback"]
    e -->|no| cancel["Cancel: nothing changes"]
```

### Recovery and previous builds

**After an interrupted change**, check `apps` and compare the command, revision and full fingerprint before trying again. A lost reply can leave the outcome unknown. An installation record identifies the selected build. A loose private copy alone cannot restore that record.

**To return to a previous build**, use [`apps --restore COMMAND`](../../../guides/local-applications.md#restore-a-previous-build) with the current command. Check both fingerprints and approve the switch. The same installation gains a revision. The outgoing build becomes its rollback copy. A failed launch never automatically chooses an older version.

**During cleanup**, an old version may still be running after two replacements, even though neither the active nor the previous entry points to it. The [live build record](../e-programs/22-program-loading.md#installed-command-lifetime) protects that copy across a storage provider restart. A later `apps --prune` can free it after the last process using it exits and all leases end. Cleanup refuses to proceed if it cannot establish the live references.

The current development reader distinguishes a [known newer request from damaged registrations](../../../manual/14-storage.md#recovering-installed-applications). On a healthy volume, a command requiring that newer request stays reserved while unrelated documents remain writable. If two registrations claim the same sealed build, the guest refuses registry access and writes to that volume. The [storage guide](../../../guides/storage.md#recover-documents-when-apps-fails) explains how to recover verified documents.

**Identity.** Four identifiers stay distinct ([ADR 027](../../decisions.md#1--identity)):

| Identifier | Stable across |
|---|---|
| Developer-generated application UUID | Releases, names and locations |
| Zosimos-generated installation UUID | Updates and moves of one installed copy |
| Content digest | One exact build |
| Volume and object IDs | One storage object within its volume |

## Design decisions

| Record | Choice |
|---|---|
| [ADR 027](../../decisions.md#027--manage-installations-in-user-space) | Registration, discovery and launch are separate user-space responsibilities. |
| [ADR 027 · Application sources](../../decisions.md#application-sources) | Support offline files and repository search and installation under the same rules. |
| [ADR 027 · Staging](../../decisions.md#private-staging-and-sealing), [registration](../../decisions.md#durable-personal-registration) | Seal a verified private copy, then publish one complete registration in a single commit. |
| [ADR 027 · Execution](../../decisions.md#installed-command-execution) | Look up personal commands only after shell commands and the boot index miss. Keep the running build. |
| [ADR 027 · Uninstall](../../decisions.md#personal-uninstall) | Remove the registration and only its unreferenced builds. User documents survive. |
| [ADR 075](../../decisions.md#075--bind-update-approval-to-the-exact-build) | Replacing a different build needs a fresh `yes`, bound to the exact package fingerprint, revision and installation. `--replace` grants no authority. |
| [ADR 027 · Bundles and versions](../../decisions.md#3--bundles-and-versions), [placement](../../decisions.md#4--placement-and-relocation) | Immutable self-contained bundles, pins, channels, a retained rollback build, side-by-side installations and relocation. |
| [ADR 027 · Transactions](../../decisions.md#11a--installation-transactions) | Recovery must expose a complete old or new installation, even across volumes. |
| [ADR 182](../../decisions.md#182--restore-the-previous-application-build-offline) | Restore a retained version offline within one installation. Verify and approve the switch, keep the outgoing build and protect later edits. [Personal restore](../../../guides/local-applications.md#restore-a-previous-build) works on the paired desktop. |
| [ADR 122](../../decisions.md#122--keep-system-updates-voluntary) | Offer network updates without forcing installation or restart. Preserve offline recovery. |
| [Update implications](../../hardware-profiles.md#implications-for-implementation) | Budget space for system and application rollback. Keep the working installation intact on failure. |

## Missing and open

- **System updates.** When should the system check or download by default? How will it authenticate a release and recover if the new system fails to boot?
- **Sources.** Who hosts and verifies packages? How can a user choose a future update source for a local file installation?
- **Versions.** Today one personal registration holds the active and previous builds. Independent local installations are required for v0.2.0. Project pins follow in v0.3.0. Relocation and machine-wide installations remain open.
- **Publishers.** No publisher verification ([20 · Trusted boot and integrity](../d-security/20-trusted-boot-and-integrity.md)).
- **Profiles.** Private profiles are design only.

## Related topics

[18 · Sandboxing and app isolation](../d-security/18-sandboxing-and-app-isolation.md) · [20 · Trusted boot and integrity](../d-security/20-trusted-boot-and-integrity.md) · [22 · Program loading](../e-programs/22-program-loading.md) · [24 · Application platform](../e-programs/24-application-platform.md)

## Where to look

- **Source.** [`user/appcheck/`](../../../../user/appcheck/), [`user/appstage/`](../../../../user/appstage/), [`user/appload/`](../../../../user/appload/), [`shared/application/`](../../../../shared/application/), [`shared/store/registration.odin`](../../../../shared/store/registration.odin), [`user/shell/install.odin`](../../../../user/shell/install.odin).
- **Tests.** [Local installation](../../../../tools/test_application.py), [live builds and approved rollback](../../../../tools/test_running_builds.py), [readers across versions](../../../../tools/test_registration_versions.py), [damaged records and ownership conflicts](../../../../tools/test_registration_controls.py).
- **Manual.** [Local applications](../../../manual/18-roadmap-and-limits.md#m6--local-applications), [Installation records](../../../code/storage.md#installation-records).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:34` for the full list.

**Live**

- [014 · Separate executable selection from boot packaging](../../decisions.md#014--separate-executable-selection-from-boot-packaging)
- [031 · Freeze the v0.1.0 MVP](../../decisions.md#031--freeze-the-v010-mvp)
- [075 · Bind update approval to the exact build](../../decisions.md#075--bind-update-approval-to-the-exact-build)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [067 · Bind declared actions to caller-selected resources](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources)
- [104 · Ship one paired kit with two host windows](../../decisions.md#104--ship-one-paired-kit-with-two-host-windows)
- [126 · Bind storage to the selected installation](../../decisions.md#126--bind-storage-to-the-selected-installation)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [132 · Select drivers from approved declarations](../../decisions.md#132--select-drivers-from-approved-declarations)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [156 · Recognize a VM disk image by its file and last clean close](../../decisions.md#156--recognize-a-vm-disk-image-by-its-file-and-last-clean-close)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)
- [190 · License the OS under MPL-2.0 and application code permissively](../../decisions.md#190--license-the-os-under-mpl-20-and-application-code-permissively)
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [096 · Measure the persistent candidate with an ordinary application](../../decisions.md#096--measure-the-persistent-candidate-with-an-ordinary-application)
- [116 · Make tiling policy replaceable](../../decisions.md#116--make-tiling-policy-replaceable)

**Design**

- [122 · Keep system updates voluntary](../../decisions.md#122--keep-system-updates-voluntary)
- [167 · Use a custom Odin compiler for applications only](../../decisions.md#167--use-a-custom-odin-compiler-for-applications-only)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

<!-- /decision-index -->
