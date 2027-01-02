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
| Installed commands and window applications | A private [`appload`](../../../../user/appload/main.odin) worker | The sealed copy on the home volume |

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

### Installed command lifetime

The [shell](../../../../user/shell/operation.odin) keeps one foreground ticket through preparation and launch. [Init](../../../../user/init/loading.odin) starts a private worker and gives it access to build selection and a single mapping route. The [worker](../../../../user/appload/main.odin) leases the selected build, reads its layout and hashes the same bytes it uses to construct page fragments. It checks the complete digest, manifest, ABI and layout. Init independently validates the page plan, permissions, entry point and fragment order. The child stays stopped while these checks run.

```mermaid
sequenceDiagram
    participant Sh as Shell
    participant I as Init
    participant W as appload worker
    participant P as Home provider
    participant C as Installed command
    Sh->>I: prepare "greet" with the foreground ticket
    I->>W: start a private loader
    W->>P: select and lease the current build
    P-->>W: registration and access to sealed bytes
    W->>I: send the plan, volume, seal and digest
    I->>I: validate the plan and record the build
    W->>I: stream page fragments while hashing the package
    W->>W: verify the complete package against the registration
    W->>P: confirm the registration is unchanged
    P-->>W: same revision and build
    W->>I: mark the image ready
    W-->>Sh: exit successfully
    Sh->>I: launch with the same ticket
    I->>C: start with only os.output
    Note over C: keeps this exact build until it exits
```

**If the selection changes**, a replacement before the worker's final check invalidates the attempt. A later update affects the next launch. Ctrl+C can cancel preparation and discard the unfinished image. Only the matching ticket can [start the child](../../../../user/init/main.odin).

**While a build is in use**, the current development source tracks it by launch ID in [init](../../../../user/init/builds.odin). The record overlaps the worker's lease and survives a view closing or the storage provider restarting. Two processes using one build release it independently. Init keeps each record until a confirmed abort or task exit. If the provider cannot establish which builds are live, it refuses [cleanup](../../../code/storage.md#installed-command-selection).

The table holds four records. Two graphical shells can launch personal commands, with [one foreground command each](../../decisions.md#066--protect-one-foreground-command-per-terminal). The desktop can open one [window application](../../../manual/09-init-and-supervision.md#installed-window-applications). Init refuses it unless a record remains for each terminal.

**Window applications** use the same loader and checks. The desktop asks init to prepare the installed build, shows its name and starts it only after the user confirms. Init then rechecks the digest and requested access and grants one window connection in place of `os.output`.

### Startup data

Arguments and grant names arrive in the read-only startup page. The runtime builds argument views there without a heap or cross-process pointers ([ADR 008](../../decisions.md#008--separate-the-executable-name-from-arguments)).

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
- **Images.** No position-independent images. The 2 MiB user region also holds the stack, guard, message buffer and startup page, leaving [2,019,328 bytes for the image](../../../manual/08-native-runtime-and-apps.md#81-anatomy-of-a-program).

## Related topics

[4 · Processes and threads](../a-kernel-core/04-processes-and-threads.md) · [23 · System libraries and ABI](23-system-libraries-and-abi.md) · [34 · Software installation and updates](../g-lifecycle/34-software-installation-and-updates.md)

## Where to look

- **Source.** [`shared/image/image.odin`](../../../../shared/image/image.odin), [`loader/main.odin`](../../../../loader/main.odin), [`user/init/main.odin`](../../../../user/init/main.odin), [`user/init/loading.odin`](../../../../user/init/loading.odin), [`user/appload/main.odin`](../../../../user/appload/main.odin).
- **Tests.** [Preparation, replacement, removal and exit](../../../../tools/test_running_builds.py), [build table and capacity](../../../../user/init/builds_test.odin).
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
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)
- [HW-02 · Instruction set](../../hardware-profiles.md#accepted-choices)
- [HW-03 · Architecture](../../hardware-profiles.md#accepted-choices)

**Design**

- [167 · Use a custom Odin compiler for applications only](../../decisions.md#167--use-a-custom-odin-compiler-for-applications-only)
- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

<!-- /decision-index -->
