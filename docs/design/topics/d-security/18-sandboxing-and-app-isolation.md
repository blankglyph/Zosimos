# 18 · Sandboxing and app isolation

[Design by topic](../README.md) › [D · Security and isolation](README.md) · Previous: [17 · Access control](17-access-control.md) · Next: [19 · Exploit mitigations](19-exploit-mitigations.md)

**Status: Partial.** Ordinary applications have private address spaces and explicit grants. Per-application profiles and a user-facing permission model are design only.

## Overview

A sandbox limits what a program can do even if it is malicious or compromised. In Zosimos, plain `rt.launch` passes no external endpoints. The launcher chooses which resources to share for a particular job.

## How it works

**Memory.** [Page tables](../a-kernel-core/06-memory-management.md) isolate ordinary applications from one another's private memory and the kernel. The prototype still [trusts drivers with DMA access](../../../manual/15-security-model.md#155-known-gaps).

**Grants.** The shell chooses which [startup grants](../../../guides/capabilities.md) to pass. A program can acquire more endpoints later through accepted offers and replies. For example, a granted directory can let it open a document within that directory.

| Program | Examples of grants |
|---|---|
| `echo` | One command-scoped output grant |
| File tool | Output and grants for the operation, such as a listing cursor or a source and destination |
| Editor | Output, input, a document or a single-name creation grant for a normal edit, and a way to request [Save As](../../decisions.md#071--let-the-shell-authorize-save-as) |
| `open PATH with app` | One read-only document and output |
| Installed command | Command output only |
| [Installed window application](../../../manual/08-native-runtime-and-apps.md#installed-window-applications) | One window connection, then at most one file the user selects for it |

```mermaid
flowchart TB
    sh["Shell<br/>holds collections, launcher and output"]
    sh -->|"output only"| echo["echo"]
    sh -->|"one document,<br/>keyboard, line"| ed["Editor"]
    sh -->|"one read-only<br/>document, output"| app["open PATH with app"]
    sh -->|"output only"| inst["Installed command"]
    init["Init"] -->|"one window connection"| win["Installed window<br/>application"]
    sh -.-x|"unavailable to these commands"| rest["Unselected folders,<br/>the launcher, the other terminal"]
```

**Isolating risky parsing.** Installing a package means parsing untrusted bytes, so that work runs in separate workers with minimal grants, away from the shell and init ([ADR 027](../../decisions.md#027--manage-installations-in-user-space)):

- [`appcheck`](../../../../user/appcheck/main.odin) gets one read-only document and output. It has no directory, input, launch or installation grant.
- [`appstage`](../../../../user/appstage/main.odin) gets the selected document, one private stage and output.
- [`appload`](../../../../user/appload/main.odin) selects a build and streams verified pages to init. It gets neither the caller's grants nor the right to start a child.

```mermaid
flowchart LR
    doc["Imported package<br/>untrusted bytes"] --> chk["appcheck<br/>read-only document, output"]
    doc --> stg["appstage<br/>document, one private stage, output"]
    stg --> seal[("Private seal<br/>on the home volume")]
    seal --> ld["appload<br/>leases the build, streams pages"]
    ld --> init["Init<br/>hashes and maps the pages"]
    init --> cmd["Installed command<br/>output only"]
```

Each box is a separate process. A parsing bug in any worker is confined to that worker's few grants.

**Faults stay local.** A fault ends only the offending task. Its peers see CLOSED or a structured completion ([ADR 006](../../decisions.md#006--keep-recovery-observable)).

## Design decisions

| Record | Choice |
|---|---|
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | Each task has a private address space. |
| [ADR 016](../../decisions.md#016--delegate-output-at-launch) | A plain launch grants nothing. |
| [ADR 027 · Package intake](../../decisions.md#local-package-intake) | A package checker runs with one read-only document and output. Checking grants nothing to the packaged application. |
| [ADR 027 · Execution](../../decisions.md#installed-command-execution) | An installed command receives only command output. Its loader cannot start a child. |
| [ADR 166](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor) | One installed window application receives a private window connection and only files the user selects. |
| [ADR 027 · Private profiles](../../decisions.md#5--private-profiles) | Bind a restricted resolver to each installation for `@settings`, `@data`, `@cache` and `@temporary`. |
| [ADR 067](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources) | Match a declared action to the selected build before launch. Never silently expand a grant. |
| [Project policy](../../decisions.md#project-policy) | Keep any future foreign-OS support in optional, isolated environments. |

## Missing and open

- **Profiles.** Per-application private data folders are design only.
- **Requested capabilities.** A version 1 package can request only command output. A version 2 package can request one window with optional access to a selected file. [ADR 189](../../decisions.md#189--compose-capabilities-per-application-action) covers per-action requests.
- **Permission interface.** The user approves the requested kinds of access when first installing a window application or replacing an installed build, selects each file and can revoke it. No screen lists or changes standing permissions.
- **Quotas.** A program can consume ordinary task slots and frames ([25 · Resource limits](../e-programs/25-resource-limits-and-accounting.md)).

## Related topics

[17 · Access control](17-access-control.md) · [24 · Application platform](../e-programs/24-application-platform.md) · [34 · Software installation and updates](../g-lifecycle/34-software-installation-and-updates.md) · [37 · Virtualization and compatibility](../g-lifecycle/37-virtualization-and-compatibility.md)

## Where to look

- **Source.** [`user/appcheck/`](../../../../user/appcheck/), [`user/appstage/`](../../../../user/appstage/), [`user/appload/`](../../../../user/appload/), [`user/shell/namespace.odin`](../../../../user/shell/namespace.odin), [`user/init/window.odin`](../../../../user/init/window.odin), [`user/compositor/chosen_file.odin`](../../../../user/compositor/chosen_file.odin).
- **Manual.** [How authority flows](../../../manual/15-security-model.md#154-how-authority-flows), [Local applications guide](../../../guides/local-applications.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:18` for the full list.

**Live**

- [005 · Give applications narrow handles](../../decisions.md#005--give-applications-narrow-handles)
- [006 · Keep recovery observable](../../decisions.md#006--keep-recovery-observable)
- [013 · Track endpoint ancestry and handle generations](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations)
- [016 · Delegate output at launch](../../decisions.md#016--delegate-output-at-launch)
- [018 · Bind an object and its rights to each test session](../../decisions.md#018--bind-an-object-and-its-rights-to-each-test-session)
- [039 · Allocate private memory separately at launch](../../decisions.md#039--allocate-private-memory-separately-at-launch)
- [055 · Let providers group scoped grants for revocation](../../decisions.md#055--let-providers-group-scoped-grants-for-revocation)
- [071 · Let the shell authorize Save As](../../decisions.md#071--let-the-shell-authorize-save-as)

**Partial**

- [004 · Allocate at launch and take turns](../../decisions.md#004--allocate-at-launch-and-take-turns)
- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [067 · Bind declared actions to caller-selected resources](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources)
- [134 · Keep one security owner per isolation group](../../decisions.md#134--keep-one-security-owner-per-isolation-group)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [180 · Use an immediate-mode API with selectively retained state](../../decisions.md#180--use-an-immediate-mode-api-with-selectively-retained-state)
- [181 · Select a replacement before resolving unsaved work](../../decisions.md#181--select-a-replacement-before-resolving-unsaved-work)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)

**Design**

- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

**Tentative**

- [140 · Limit audio capture to authorized sources and lifetimes](../../decisions.md#140--limit-audio-capture-to-authorized-sources-and-lifetimes)
- [141 · Isolate audio processing by authority and failure impact](../../decisions.md#141--isolate-audio-processing-by-authority-and-failure-impact)

<!-- /decision-index -->
