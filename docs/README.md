# Zosimos documentation

Download the [v0.1.0](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0) kit and [verify the ZIP](guides/getting-started.md#start-from-the-image-kit), or run `make run-mvp` from source. Both start the same Q35 graphical system. [Choose a window](guides/getting-started.md#choose-an-execution-profile) for KVM or software emulation.

For a first session, start with [the graphical walkthrough](guides/getting-started.md) or the [serial shell](../README.md#serial-shell). To see how it works, [follow `echo hello` from the shell to a new process](guides/architecture.md). For a complete description of the design and the running system, chapter by chapter, read [the Zosimos manual](manual/README.md).

| Folder | What belongs here | Start with |
| --- | --- | --- |
| `manual/` | The complete system manual: design and working of every subsystem | [Manual home](manual/README.md) · [Introduction](manual/01-introduction.md) · [System calls](manual/07-system-call-reference.md) |
| `code/` | Current interfaces and source walkthroughs | [Function index](code/README.md) · [Native ABI](code/abi.md) · [Shared data layouts](code/contracts.md) |
| `guides/` | Explanations, experiments and migration steps | [Boot and memory](guides/boot-and-memory.md) · [Lab](guides/lab.md) · [ABI migration](guides/abi-migration.md) · [Glossary](guides/glossary.md) |
| `design/` | Current choices, rationale and implementation status | [Architecture decisions](design/decisions.md) · [Hardware profiles](design/hardware-profiles.md) · [Design by topic](design/topics/README.md) · [Application installation](design/decisions.md#027--manage-installations-in-user-space) |

## Follow a subsystem

- **Capabilities.** [Try two shell experiments and build a document reader](guides/capabilities.md). Then trace [how the kernel checks, copies and revokes handles](manual/06-capabilities-and-ipc.md).
- **Storage.** Start with [using storage](guides/storage.md), then trace [a native save and recovery](code/storage.md). [ADR 021](design/decisions.md#021--resolve-names-from-granted-collections) explains application views and collection grants. For v2, see the [host record codec](code/storage-v2.md) and [object index design](design/decisions.md#026--index-complete-object-records-by-id).
- **Applications.** [Build and install a local command](guides/local-applications.md), then follow [the runtime and launch process](manual/08-native-runtime-and-apps.md).
- **Desktop.** See how [the compositor](manual/11-graphics-and-display.md#114-the-compositor) displays windows and [the terminal](manual/12-terminal-and-input.md) routes input.
- **Supervision.** Read about [init’s responsibilities](manual/09-init-and-supervision.md), [desktop recovery](design/decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy) and [recovery capacity](manual/09-init-and-supervision.md#914-recovery-capacity).
- **Access control.** The [security model](manual/15-security-model.md) describes the trust boundaries. See [how a service enforces a session's rights](manual/06-capabilities-and-ipc.md#how-a-service-limits-what-a-method-can-do).

## Design and testing

The [decision index](manual/17-design-decisions.md) connects each rule to the subsystem it affects. [Design by topic](design/topics/README.md) groups the same decisions by operating system area, from the kernel to the user, and marks what is missing. See [release scope and limits](manual/18-roadmap-and-limits.md) for the supported environment.

The [testing chapter](manual/16-testing.md) describes the host and guest suites. The [lab guide](guides/lab.md#1-trace-a-command) shows how to reproduce the QEMU transcripts in `build/*.log`.
