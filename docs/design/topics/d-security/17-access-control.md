# 17 · Access control

[Design by topic](../README.md) › [D · Security and isolation](README.md) · Previous: [16 · Identity and authentication](16-identity-and-authentication.md) · Next: [18 · Sandboxing and app isolation](18-sandboxing-and-app-isolation.md)

**Implemented.** Tasks use capabilities to reach services. A name, number or path alone grants no access. [Names and authority](../../../guides/capabilities.md#names-and-authority).

## Overview

Access control decides whether an operation is allowed. Consider two ways to decide whether a program may read a document.

- With an **access control list** (ACL), the system checks the caller's identity or group membership against rules attached to the object.
- With a **capability**, the program presents a protected reference carrying specific rights. In Zosimos the kernel checks the endpoint and the filesystem checks what the session permits. A program can know the path of a second document and still have no way to open it.

This makes **least authority** practical. Give a previewer access to the selected document and its output destination. If it also has access to your whole directory, a caller might trick it into using that broader access to display another file. This is the **confused deputy** problem. Using the caller's document grant for this operation avoids that mistake. A service with wider rights still has to choose carefully which ones it uses on behalf of a caller.

```mermaid
flowchart TB
    subgraph CAP["Capabilities, as in Zosimos"]
        direction TB
        p2["Previewer has read access<br/>to note.txt"] -->|"uses its handle"| k2{"Kernel checks the handle.<br/>Provider checks the session's rights."}
        k2 -->|allowed| o2["note.txt"]
        p2 -.-x|"knows the name,<br/>lacks access"| o3["secret.txt"]
    end
    subgraph ACL["Access control lists"]
        direction TB
        p1["Program running as alice"] -->|"open /home/bob/secret.txt"| k1{"Compare the file's rules<br/>with alice's identity"}
        k1 -->|"allowed or denied"| o1["secret.txt"]
    end
```

## How it works

**Handles.** Each task has a 32-slot capability table. A handle names a slot and that slot's *generation*: `generation × 32 + slot`. Clearing a slot increments its generation, so an old handle can never reach the slot's next occupant ([manual 6.1](../../../manual/06-capabilities-and-ipc.md#61-handles)). The kernel checks every handle on every use.

```mermaid
flowchart LR
    h["Handle 103"] --> div["103 = 3 × 32 + 7"]
    div --> slot["slot 7"]
    div --> gen["generation 3"]
    slot --> t{"Is slot 7 now<br/>at generation 3?"}
    gen --> t
    t -->|yes| ok["Check the entry's kind<br/>and permitted operation"]
    t -->|"no: the slot was cleared<br/>and reused since"| bad["Rejected<br/>as stale"]
```

**Kinds of capability.** A Receive lets you accept calls. An Endpoint lets you call one method of one task. A Request lets you collect a submission. A Wait lets you collect one child's completion. Building, inspecting and stopping children require [other capabilities](../../../manual/06-capabilities-and-ipc.md#62-capability-kinds).

**Least authority at launch.** Each task starts with its own Receive. A [plain launch](../../decisions.md#016--delegate-output-at-launch) passes no external endpoints. The shell selects grants for the requested operation.

- `echo` gets one terminal output grant. It can print but cannot read a key.
- Editing an existing document gives the editor access to that document. It can save it without the right to list its folder. [Save As](../../decisions.md#071--let-the-shell-authorize-save-as) asks the shell to authorize a new destination.
- `open note with app` gives a declared reader output and the selected read-only document. The shell resolves the path and passes no arguments.

**Delegation and revocation.** Copying an endpoint links the copy to its source. A grantor can revoke one branch, and every copy below it closes while other holders keep working ([ADR 013](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations)). A revoked endpoint becomes a tombstone that keeps its slot until closed. The shell uses this to withdraw a command's output grant when it returns, so a leftover helper cannot write into the next prompt ([ADR 062](../../decisions.md#062--scope-terminal-output-to-the-command)).

**Rights at the server.** A server sees only which method was called, not which branch of a delegation called it. Services therefore give each session its own method and keep that session's object and rights in their own table ([ADR 018](../../decisions.md#018--bind-an-object-and-its-rights-to-each-test-session)). Request bytes cannot select a sibling object.

**Temporary access.** A provider can put a set of grants in one revocation group. One controller can then withdraw a temporary project grant and everything opened through it ([ADR 055](../../decisions.md#055--let-providers-group-scoped-grants-for-revocation)).

**Authority flow.** The kernel gives init the authority to start and connect tasks. Each task can issue endpoints to its own methods. This diagram follows selected grants on the graphical boot. See the [security model](../../../manual/15-security-model.md#154-how-authority-flows) for more roles.

```mermaid
flowchart TD
    K["Kernel bootstrap"] -->|"Factory, port delegation,<br/>frame statistics, boot bundle"| INIT["Init"]
    INIT -->|"device grants"| DRV["Drivers and display"]
    INIT -->|"raw key events, reset"| INPUT["Input service"]
    INIT -->|"keys, status, target"| TS["Terminal session"]
    INIT -->|"focus"| SCENE["Compositor"]
    INIT -->|"display, actions, session,<br/>snapshot, window launcher"| DESK["Desktop supervisor"]
    INIT -->|"output, launcher, collections"| SH["Shell"]
    TS -->|"controller, active input and line"| SH
    SH -->|"output only"| ECHO["echo"]
    SH -->|"one object"| FILES["files"]
    SH -->|"one document, keyboard, line"| EDIT["Editor"]
    DESK -->|"one surface, snapshot copy"| VIEW["Terminal view"]
    INIT -->|"one window connection"| APP["Installed window application"]
```

## Design decisions

| Record | Choice |
|---|---|
| [ADR 005](../../decisions.md#005--give-applications-narrow-handles) | Give applications narrow, task-local handles. Grant input and output separately. |
| [ADR 010](../../decisions.md#010--copy-request-endpoints-and-move-reply-handles), [ADR 013](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations) | Delegation copies an endpoint. A grantor can revoke one branch without disturbing other holders. |
| [ADR 011](../../decisions.md#011--name-startup-grants-and-report-io-progress) | Startup grants have names. A released name cannot gain authority through slot reuse. |
| [ADR 016](../../decisions.md#016--delegate-output-at-launch) | A plain launch passes no external endpoints. |
| [ADR 018](../../decisions.md#018--bind-an-object-and-its-rights-to-each-test-session) | Servers bind each session to its object and rights. |
| [ADR 021](../../decisions.md#021--resolve-names-from-granted-collections) | A name resolves only within the caller's granted collections. |
| [ADR 054](../../decisions.md#054--construct-related-grants-from-one-authorized-session) | One trusted issuer constructs each set of related grants. |
| [ADR 055](../../decisions.md#055--let-providers-group-scoped-grants-for-revocation) | Temporary grants can be withdrawn as a group. |
| [ADR 062](../../decisions.md#062--scope-terminal-output-to-the-command), [ADR 063](../../decisions.md#063--limit-process-control-to-authorized-commands) | Terminal output is scoped to one command. Inspecting and stopping a task are separate rights. |
| [ADR 067](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources) | The user selects the object for a declared action. Arguments remain data. |

## Missing and open

- **Users.** No user-level permissions or consent interface for granting access ([16 · Identity](16-identity-and-authentication.md)).
- **Control handles.** A control handle can derive an endpoint for any method of its child. Only init holds them for system services ([known gaps](../../../manual/15-security-model.md#155-known-gaps)).
- **Message copies.** The kernel copies the whole 528-byte message record. Services must clear their replies so another client's bytes cannot leak.

## Related topics

[7 · Inter-process communication](../a-kernel-core/07-inter-process-communication.md) · [14 · File systems](../c-data/14-file-systems.md) · [18 · Sandboxing and app isolation](18-sandboxing-and-app-isolation.md)

## Where to look

- **Source.** [`kernel/capability.odin`](../../../../kernel/capability.odin), [`kernel/syscall.odin`](../../../../kernel/syscall.odin).
- **Tests.** [`tools/test.py`](../../../../tools/test.py), [`kernel/capability_test.odin`](../../../../kernel/capability_test.odin).
- **Manual.** [Capabilities and IPC](../../../manual/06-capabilities-and-ipc.md), [Security model](../../../manual/15-security-model.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:17` for the full list.

**Live**

- [003 · Separate mechanism from policy](../../decisions.md#003--separate-mechanism-from-policy)
- [005 · Give applications narrow handles](../../decisions.md#005--give-applications-narrow-handles)
- [010 · Copy request endpoints and move reply handles](../../decisions.md#010--copy-request-endpoints-and-move-reply-handles)
- [011 · Name startup grants and report I/O progress](../../decisions.md#011--name-startup-grants-and-report-io-progress)
- [013 · Track endpoint ancestry and handle generations](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations)
- [016 · Delegate output at launch](../../decisions.md#016--delegate-output-at-launch)
- [018 · Bind an object and its rights to each test session](../../decisions.md#018--bind-an-object-and-its-rights-to-each-test-session)
- [021 · Resolve names from granted collections](../../decisions.md#021--resolve-names-from-granted-collections)
- [033 · Give each terminal one foreground job at a time](../../decisions.md#033--give-each-terminal-one-foreground-job-at-a-time)
- [054 · Construct related grants from one authorized session](../../decisions.md#054--construct-related-grants-from-one-authorized-session)
- [055 · Let providers group scoped grants for revocation](../../decisions.md#055--let-providers-group-scoped-grants-for-revocation)
- [060 · Activate input after the selected frame](../../decisions.md#060--activate-input-after-the-selected-frame)
- [062 · Scope terminal output to the command](../../decisions.md#062--scope-terminal-output-to-the-command)
- [063 · Limit process control to authorized commands](../../decisions.md#063--limit-process-control-to-authorized-commands)
- [069 · Keep the working directory by grant](../../decisions.md#069--keep-the-working-directory-by-grant)
- [070 · Move documents atomically within a volume](../../decisions.md#070--move-documents-atomically-within-a-volume)
- [071 · Let the shell authorize Save As](../../decisions.md#071--let-the-shell-authorize-save-as)
- [075 · Bind update approval to the exact build](../../decisions.md#075--bind-update-approval-to-the-exact-build)
- [183 · Keep the terminal editor open on Save](../../decisions.md#183--keep-the-terminal-editor-open-on-save)

**Partial**

- [020 · Use independent filesystem services](../../decisions.md#020--use-independent-filesystem-services)
- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [029 · Separate terminal text from interactive operations](../../decisions.md#029--separate-terminal-text-from-interactive-operations)
- [040 · Bind input generations to authorized targets](../../decisions.md#040--bind-input-generations-to-authorized-targets)
- [067 · Bind declared actions to caller-selected resources](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources)
- [084 · Use protected memory objects and bounded copies](../../decisions.md#084--use-protected-memory-objects-and-bounded-copies)
- [105 · Select windows by lifetime](../../decisions.md#105--select-windows-by-lifetime)
- [106 · Present final pixels from the isolated renderer](../../decisions.md#106--present-final-pixels-from-the-isolated-renderer)
- [110 · Grant the renderer independent read access to surfaces](../../decisions.md#110--grant-the-renderer-independent-read-access-to-surfaces)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)
- [131 · Keep PCI ownership checks in the kernel](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel)
- [132 · Select drivers from approved declarations](../../decisions.md#132--select-drivers-from-approved-declarations)
- [133 · Identify live PCI functions by lifetime](../../decisions.md#133--identify-live-pci-functions-by-lifetime)
- [134 · Keep one security owner per isolation group](../../decisions.md#134--keep-one-security-owner-per-isolation-group)
- [146 · Protect boot storage at command submission](../../decisions.md#146--protect-boot-storage-at-command-submission)
- [148 · Separate driver ownership from coordination](../../decisions.md#148--separate-driver-ownership-from-coordination)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [180 · Use an immediate-mode API with selectively retained state](../../decisions.md#180--use-an-immediate-mode-api-with-selectively-retained-state)
- [181 · Select a replacement before resolving unsaved work](../../decisions.md#181--select-a-replacement-before-resolving-unsaved-work)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [HW-14 · Display server and compositor, recovery, focus, keyboard, input service placement](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [116 · Make tiling policy replaceable](../../decisions.md#116--make-tiling-policy-replaceable)

**Design**

- [122 · Keep system updates voluntary](../../decisions.md#122--keep-system-updates-voluntary)
- [167 · Use a custom Odin compiler for applications only](../../decisions.md#167--use-a-custom-odin-compiler-for-applications-only)
- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)
- [HW-05 · Platform](../../hardware-profiles.md#accepted-choices)

**Tentative**

- [140 · Limit audio capture to authorized sources and lifetimes](../../decisions.md#140--limit-audio-capture-to-authorized-sources-and-lifetimes)
- [141 · Isolate audio processing by authority and failure impact](../../decisions.md#141--isolate-audio-processing-by-authority-and-failure-impact)
- [144 · Use one audio buffer lifecycle across transports](../../decisions.md#144--use-one-audio-buffer-lifecycle-across-transports)

<!-- /decision-index -->
