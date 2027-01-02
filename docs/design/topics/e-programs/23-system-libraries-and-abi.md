# 23 · System libraries and ABI

[Design by topic](../README.md) › [E · Running programs](README.md) · Previous: [22 · Program loading](22-program-loading.md) · Next: [24 · Application platform](24-application-platform.md)

**Status: Partial.** The Odin native runtime and ABI 22 work, including the optional Odin heap. The ABI is unstable by policy.

## Overview

The *application binary interface* (ABI) is the binary contract between programs and the OS: system call numbers and arguments, calling conventions, and the layout of shared data structures. System libraries wrap it in friendlier functions. On Unix-like systems that is the C library, libc. A stable ABI lets old binaries keep running on new OS versions, at the cost of carrying old interfaces forever.

## How it works

**The native runtime.** Programs import [`os:native`](../../../../shared/native/) as `rt`. It wraps system calls and common protocols ([runtime reference](../../../manual/08-native-runtime-and-apps.md#85-runtime-reference)):

- **Process.** Read arguments and startup grants by name, then exit.
- **Text.** Write and read text, splitting output at UTF-8 boundaries and retrying partial writes.
- **Children.** Launch, wait, capture output and offer grants.
- **Events.** Wait for several handles with a deadline, read `monotonic_ns` and match results to the original handles.
- **Terminal.** Line editing and foreground handoff.

A separate [storage client](../../../../shared/storage/client.odin), `fs`, wraps the filesystem protocol.

```mermaid
flowchart TB
    app["Your program"] --> fs["Storage client fs<br/>open, list, save"]
    app --> rt["Native runtime rt<br/>launch, wait, write, read, wait_until"]
    fs --> rt
    rt --> stub["invoke stub<br/>number in RAX, arguments in RDI, RSI, RDX, RCX"]
    stub -->|"int 0x80"| k["Kernel, native ABI 22"]
    k -->|"CALL delivers messages to"| svc["Services: terminal session,<br/>filesystem provider, init"]
```

**Calling the kernel.** A small assembly stub puts the call number and up to four arguments in registers and executes `int 0x80`. Larger data uses the task's private buffer page ([3 · Interrupts and system calls](../a-kernel-core/03-interrupts-exceptions-and-system-calls.md)).

**Versioning.** The [native ABI](../../../../shared/abi/abi.odin) is currently 22. Init checks it at boot. Under [ADR 169](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately), a breaking change to the binary contract requires a new ABI. Version service interfaces separately. A private change requires matching internal participants while preserving unaffected application binaries. The [project policy](../../decisions.md#project-policy) makes no general promise of backward compatibility during experimentation. See [ABI migration](../../../guides/abi-migration.md).

**Writing a program today.** Applications may use static buffers, select the [SDK heap](../../../guides/local-applications.md#using-the-odin-heap) or build an allocator on [private regions](../../../manual/07-system-call-reference.md#private-memory-extension). They must copy IPC results before the next call and reacquire grants after a service restart ([manual 8.12](../../../manual/08-native-runtime-and-apps.md#812-what-the-platform-does-for-you-and-what-it-does-not-yet)). Pure logic can be tested on the host with `odin test`.

## Design decisions

| Record | Choice |
|---|---|
| [Project policy](../../decisions.md#project-policy) | Version internal contracts, reject incompatible participants and rebuild together. No backward compatibility commitment during experimentation. |
| [Application developer experience](../../decisions.md#application-developer-experience) | A developer should build, run, test and update an application without changing OS source. Shared libraries and services should absorb repeated IPC and recovery work. |
| [ADR 001](../../decisions.md#001--own-the-kernel-and-boot-path) | Freestanding Odin with contextless procedures or explicit C calling conventions and a nil default allocator. |
| [ADR 005](../../decisions.md#005--give-applications-narrow-handles) | Keep system calls flat and wrap protocols in Odin. |
| [ADR 045](../../decisions.md#045--wait-for-events-until-an-absolute-deadline) | The runtime exposes monotonic time and a wait result that distinguishes readiness, closure, expiry and errors. |
| [HW-02](../../hardware-profiles.md#accepted-choices) | Native applications target x86-64-v3. |

## Missing and open

- **Stability.** No stable ABI commitment.
- **Memory.** [ADR 175](../../decisions.md#choosing-an-application-allocator) calls for an explicitly selected Odin heap with lazy backing. The [installed test](../../../../tools/test_memory_heap.py) exercises both resize policies. Keep allocator values out of the OS ABI.
- **Languages.** Only Odin. No runtimes for other languages.
- **CPU features.** x86-64-v3 state is not enabled. Only FXSAVE is ([HW-02](../../hardware-profiles.md#accepted-choices)).
- **Foreign APIs.** A C library or POSIX layer would belong to an optional compatibility environment ([37 · Virtualization and compatibility](../g-lifecycle/37-virtualization-and-compatibility.md)).

## Related topics

[3 · Interrupts, exceptions and system calls](../a-kernel-core/03-interrupts-exceptions-and-system-calls.md) · [22 · Program loading](22-program-loading.md) · [24 · Application platform](24-application-platform.md)

## Where to look

- **Source.** [`shared/native/`](../../../../shared/native/), [`shared/abi/abi.odin`](../../../../shared/abi/abi.odin), [`shared/storage/client.odin`](../../../../shared/storage/client.odin).
- **Manual.** [Native runtime and applications](../../../manual/08-native-runtime-and-apps.md), [Native ABI](../../../code/abi.md), [ABI migration](../../../guides/abi-migration.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:23` for the full list.

**Live**

- [001 · Own the kernel and boot path](../../decisions.md#001--own-the-kernel-and-boot-path)
- [005 · Give applications narrow handles](../../decisions.md#005--give-applications-narrow-handles)
- [007 · Keep service methods in user space](../../decisions.md#007--keep-service-methods-in-user-space)
- [008 · Separate the executable name from arguments](../../decisions.md#008--separate-the-executable-name-from-arguments)
- [011 · Name startup grants and report I/O progress](../../decisions.md#011--name-startup-grants-and-report-io-progress)
- [015 · Derive argument limits from the launch format](../../decisions.md#015--derive-argument-limits-from-the-launch-format)
- [019 · Define native tools by their actions](../../decisions.md#019--define-native-tools-by-their-actions)
- [045 · Wait for events until an absolute deadline](../../decisions.md#045--wait-for-events-until-an-absolute-deadline)
- [050 · Report each closed endpoint in a wait](../../decisions.md#050--report-each-closed-endpoint-in-a-wait)
- [051 · Return wait results in the private buffer page](../../decisions.md#051--return-wait-results-in-the-private-buffer-page)
- [183 · Keep the terminal editor open on Save](../../decisions.md#183--keep-the-terminal-editor-open-on-save)

**Partial**

- [029 · Separate terminal text from interactive operations](../../decisions.md#029--separate-terminal-text-from-interactive-operations)
- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [052 · Combine synchronous calls with waitable operations](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [180 · Use an immediate-mode API with selectively retained state](../../decisions.md#180--use-an-immediate-mode-api-with-selectively-retained-state)
- [181 · Select a replacement before resolving unsaved work](../../decisions.md#181--select-a-replacement-before-resolving-unsaved-work)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [190 · License the OS under MPL-2.0 and application code permissively](../../decisions.md#190--license-the-os-under-mpl-20-and-application-code-permissively)
- [HW-02 · Instruction set](../../hardware-profiles.md#accepted-choices)
- [HW-03 · Architecture](../../hardware-profiles.md#accepted-choices)
- [HW-11 · Graphics API, Vulkan version, surface transport](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [032 · Keep text layout native and the shaper replaceable](../../decisions.md#032--keep-text-layout-native-and-the-shaper-replaceable)

**Design**

- [167 · Use a custom Odin compiler for applications only](../../decisions.md#167--use-a-custom-odin-compiler-for-applications-only)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

**Tentative**

- [137 · Negotiate audio streams through one native interface](../../decisions.md#137--negotiate-audio-streams-through-one-native-interface)
- [144 · Use one audio buffer lifecycle across transports](../../decisions.md#144--use-one-audio-buffer-lifecycle-across-transports)

<!-- /decision-index -->
