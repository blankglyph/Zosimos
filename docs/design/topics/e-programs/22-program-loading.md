# 22 · Program loading

[Design by topic](../README.md) › [E · Running programs](README.md) · Previous: [21 · Auditing](../d-security/21-auditing.md) · Next: [23 · System libraries and ABI](23-system-libraries-and-abi.md)

**Status: Implemented** for static executables. Dynamic linking does not exist.

## Overview

A program loader turns an executable file into a running process. It reads the file's headers, maps each segment (code, read-only data, writable data) with the right permissions, sets up a stack with arguments, and jumps to the entry point. Many systems also *dynamically link*: they load shared libraries at startup and patch addresses so several programs share one copy of common code.

## How it works

**One set of rules.** A [shared ELF reader](../../../../shared/image/image.odin) accepts only what Zosimos produces ([manual 3.3](../../../manual/03-boot.md#33-elf-acceptance-rules)):

- 64-bit, little-endian, `ET_EXEC`, x86-64.
- At most eight load segments, all inside the image window at `0x40000000`, up to 2,019,328 bytes.
- Segment permissions must be valid, and no segment may be writable and executable.

**Three loaders, one kernel interface.** The kernel never parses executables. It only maps validated pages one at a time ([ADR 003](../../decisions.md#003--separate-mechanism-from-policy)):

| Program | Who parses it | Where the bytes come from |
|---|---|---|
| Init | The UEFI loader | The boot bundle, before the kernel starts |
| Boot programs such as the shell and `echo` | Init | The read-only boot bundle mapped into init |
| Installed commands | A private [`appload`](../../../../user/appload/main.odin) worker | The sealed copy on the home volume |

```mermaid
flowchart LR
    subgraph SRC["Where the bytes come from"]
        bt[("Boot bundle")]
        seal[("Sealed copy on<br/>the home volume")]
    end
    bt -->|"init's ELF"| L["UEFI loader"]
    bt -->|"boot programs"| I["Init"]
    seal --> W["appload worker"]
    W -->|"page plan and fragments"| I
    L -->|"page recipes in<br/>the Boot record"| K["Kernel:<br/>maps validated pages only,<br/>never parses ELF"]
    I -->|"MAP one page at a time"| K
```

**Finding a program.** The shell first checks its own commands. It then asks init to launch a *selector*, 1–255 exact bytes. Init looks it up in a read-only boot index that maps public selectors to archive keys, kept separate from the diagnostic label ([ADR 014](../../decisions.md#014--separate-executable-selection-from-boot-packaging)). A miss in a main shell can then try the user's installed commands.

```mermaid
flowchart TD
    a["User types a command name"] --> b{"One of the shell's<br/>own commands?"}
    b -->|yes| sh["The shell runs it"]
    b -->|no| c{"Selector in the<br/>read-only boot index?"}
    c -->|yes| boot["Init loads the<br/>bundled program"]
    c -->|no| d{"Main shell with<br/>persistent storage?"}
    d -->|no| err["Report an unknown command"]
    d -->|yes| e{"Installed command<br/>with that name?"}
    e -->|yes| inst["Load the installed build<br/>through appload"]
    e -->|no| err
```

**Installed commands.** The loader worker leases the selected build from the storage provider and checks the package. It sends init a bounded page plan and fragments. Init hashes the same bytes it maps, checks the complete digest, manifest, ABI and layout against the selected build, and starts the child only once everything matches. The running process keeps its exact build even if the user updates the command meanwhile ([ADR 027](../../decisions.md#installed-command-execution)).

```mermaid
sequenceDiagram
    participant Sh as Shell
    participant W as appload worker
    participant P as Home provider
    participant I as Init
    participant C as Installed command
    Sh->>W: start a private loader for "greet"
    W->>P: select and lease the current build
    P-->>W: registration and sealed bytes
    W->>W: check the package
    W->>I: page plan and fragments
    I->>I: hash the mapped bytes, check digest, manifest, ABI and layout
    W->>P: confirm the registration is unchanged
    I->>C: start with only os.output
    Note over C: keeps this exact build until it exits
```

The diagram is simplified. The shell's foreground ticket covers the whole sequence, so Ctrl+C can abort the unstarted child.

**Startup data.** Arguments and grant names arrive in the read-only startup page. The runtime builds argument views there without a heap or cross-process pointers ([ADR 008](../../decisions.md#008--separate-the-executable-name-from-arguments)).

## Design decisions

| Record | Choice |
|---|---|
| [ADR 003](../../decisions.md#003--separate-mechanism-from-policy) | The UEFI loader parses the initial ELF. Init parses boot programs. A private worker parses installed programs. The kernel sees only validated page descriptions. |
| [ADR 019](../../decisions.md#019--define-native-tools-by-their-actions) | Use static ELF64 with validated segment descriptions. |
| [ADR 014](../../decisions.md#014--separate-executable-selection-from-boot-packaging) | A public selector of 1–255 bytes is independent of the archive key and diagnostic label. |
| [ADR 027 · Execution](../../decisions.md#installed-command-execution) | Hash the same bytes used for mapping. Check the digest, manifest, ABI and layout before the child starts. Keep the running build until exit. |
| [ADR 066](../../decisions.md#066--protect-one-foreground-command-per-terminal) | Validate the image layout before selecting a protected reservation. |

## Missing and open

- **Linking.** No dynamic linking or shared libraries. [ADR 027](../../decisions.md#3--bundles-and-versions) plans bundles that carry their own private libraries.
- **Images.** No position-independent images. Images are limited to 2 MiB.

## Related topics

[4 · Processes and threads](../a-kernel-core/04-processes-and-threads.md) · [23 · System libraries and ABI](23-system-libraries-and-abi.md) · [34 · Software installation and updates](../g-lifecycle/34-software-installation-and-updates.md)

## Where to look

- **Source.** [`shared/image/image.odin`](../../../../shared/image/image.odin), [`loader/main.odin`](../../../../loader/main.odin), [`user/init/main.odin`](../../../../user/init/main.odin), [`user/init/loading.odin`](../../../../user/init/loading.odin), [`user/appload/main.odin`](../../../../user/appload/main.odin).
- **Manual.** [ELF acceptance rules](../../../manual/03-boot.md#33-elf-acceptance-rules), [The launch protocol](../../../manual/09-init-and-supervision.md#95-the-launch-protocol), [The application index](../../../manual/09-init-and-supervision.md#96-the-application-index).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:22` for the full list.

**Live**

- [003 · Separate mechanism from policy](../../decisions.md#003--separate-mechanism-from-policy)
- [008 · Separate the executable name from arguments](../../decisions.md#008--separate-the-executable-name-from-arguments)
- [011 · Name startup grants and report I/O progress](../../decisions.md#011--name-startup-grants-and-report-io-progress)
- [014 · Separate executable selection from boot packaging](../../decisions.md#014--separate-executable-selection-from-boot-packaging)
- [015 · Derive argument limits from the launch format](../../decisions.md#015--derive-argument-limits-from-the-launch-format)
- [016 · Delegate output at launch](../../decisions.md#016--delegate-output-at-launch)
- [019 · Define native tools by their actions](../../decisions.md#019--define-native-tools-by-their-actions)
- [039 · Allocate private memory separately at launch](../../decisions.md#039--allocate-private-memory-separately-at-launch)
- [064 · Control foreground work from preparation through completion](../../decisions.md#064--control-foreground-work-from-preparation-through-completion)
- [066 · Protect one foreground command per terminal](../../decisions.md#066--protect-one-foreground-command-per-terminal)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [067 · Bind declared actions to caller-selected resources](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [HW-02 · Instruction set](../../hardware-profiles.md#accepted-choices)
- [HW-03 · Architecture](../../hardware-profiles.md#accepted-choices)

<!-- /decision-index -->
