# 17 · Access control

[Design by topic](../README.md) › [D · Security and isolation](README.md) · Previous: [16 · Identity and authentication](16-identity-and-authentication.md) · Next: [18 · Sandboxing and app isolation](18-sandboxing-and-app-isolation.md)

**Implemented.** Tasks use capabilities to reach services. A name, number or path alone grants no access. [Try it in the shell](../../../guides/capabilities.md#try-it-in-the-shell).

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
