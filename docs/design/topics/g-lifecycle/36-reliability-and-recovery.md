# 36 · Reliability and recovery

[Design by topic](../README.md) › [G · Lifecycle and operations](README.md) · Previous: [35 · Logging, tracing and debugging](35-logging-tracing-and-debugging.md) · Next: [37 · Virtualization and compatibility](37-virtualization-and-compatibility.md)

**Status: Partial.** The Q35 grid supports guest power changes and bounded service recovery under [resource pressure](../../../../tools/test_lifecycle.py). General hang detection, driver recovery and system repair remain open.

## Overview

Reliability means a failure costs the user as little as possible:

- **Contain it.** One crashed program does not take others down.
- **Recover from it.** Restart services and reconnect clients.
- **Protect data.** Work the system said was saved survives power loss.
- **Be honest.** When the outcome of an operation is unknown, say so instead of guessing.

It also covers repairing a machine that no longer boots, and backups.

## How it works

Zosimos handles failure in layers. Each layer names who notices, who decides and what survives:

| Failure | What happens | What survives |
|---|---|---|
| A program faults | The kernel ends only that task, frees its memory and handles, and gives its waiter a fault record. Calls to it return CLOSED. | Every other task |
| A shell fails | Init replaces the shell automatically up to three times. Then [Ctrl+R in the selected stopped window](../../decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal) requests one attempt. Reactivate with Ctrl+]. | The terminal's text, retained draft and other terminals |
| A terminal session exits | [Ctrl+1 or Ctrl+2](../../decisions.md#083--contain-session-loss-to-one-terminal) at the warning starts an empty terminal in the affected slot. | The other session, its applications and saved documents |
| A terminal view fails | The desktop retries up to three times, then shows a trusted retry panel in that slot. | The session, its programs and the sibling window |
| The compositor or input service fails | Init reports the exit. The desktop asks for a replacement, gives views fresh grants, requests complete redraws and requires explicit refocus. | Applications, terminal sessions and drafts |
| The desktop supervisor fails | Init replaces it. The successor rebuilds the layout from both sessions' records. | Shells, sessions and open windows |
| The host Vulkan presenter exits | The [launcher](../../../guides/getting-started.md#recovery) pauses the VM and tries one automatic reconnection. A second failure requires a decision in the host terminal. | Guest state, while QEMU and the monitor still work |
| The paired display driver exits | After a single device reset attempt, another unrecoverable display failure parks input. The last image may still show a teal title bar and text cursor. F12 requires a working display service. | Durable saves on disk |
| An installed window application fails or stops responding | Init keeps the exact launch and stop right. The desktop shows the state and the user can stop that instance with [F5, X, then Y](../../../guides/local-applications.md#open-field-beside-two-terminals). | Both terminals and confirmed saves. Unsaved changes in that application are lost. |
| The kernel or an essential service stops | The machine halts. On the paired kit the [host launcher warns](../../../guides/getting-started.md#if-zosimos-stops-while-you-are-working) that the picture is stale and a recent save may be uncertain. | Confirmed durable saves |
| A storage provider fails | Init allows three replacements per provider. Clients must reopen with fresh authority. | Durable revisions and independent volumes. A new RAM instance starts empty. |
| Power fails during a save | Mount recovers the complete old or new revision, or refuses the volume. | Every acknowledged save |
| A reply is lost | The caller treats the result as uncertain and reconciles by identity and commit token before retrying. | Correctness: no blind retry |

**Example: a shell fails.** The sequence below shows the principles at work. Note the deliberate reactivation at the end:

```mermaid
sequenceDiagram
    participant Sh as Shell
    participant I as Init
    participant T as Terminal session
    participant U as User
    Sh->>Sh: faults
    I->>I: collect the fault, withdraw the shell's output copies
    I->>T: queue "init: shell faulted"
    I->>I: wait out the backoff
    I->>Sh: start a replacement with fresh grants
    T->>U: show the recovery state
    U->>T: Ctrl+] to reactivate
    Note over T: only now can typing reach the new shell
```

**Principles behind the table:**

- **Fresh authority after restart.** An old handle cannot silently reconnect to a replacement ([ADR 006](../../decisions.md#006--keep-recovery-observable)).
- **No stale input after recovery.** Pending keystrokes are discarded and deliberate reactivation is required ([ADR 033](../../decisions.md#033--give-each-terminal-one-foreground-job-at-a-time)).
- **Reserved recovery capacity.** Ordinary work cannot use up what a replacement needs ([ADR 056](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role)).
- **Independent progress.** A stalled peer must not freeze unrelated work, so readiness and waitable requests replace blocking calls where it matters ([ADR 052](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations)).
- **Uncertainty is a result.** A missing reply never proves rollback ([ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)).

## Design decisions

| Record | Choice |
|---|---|
| [ADR 006](../../decisions.md#006--keep-recovery-observable) | A fault ends only the offender. Pending calls to a lost peer return CLOSED. |
| [ADR 017](../../decisions.md#017--supervise-the-shell-in-init), [ADR 035](../../decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy) | Bounded shell restarts. Init observes core exits and the desktop decides graphical recovery. |
| [ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings), [ADR 074](../../decisions.md#074--recover-the-latest-committed-metadata) | Recover a whole revision or refuse to mount. Treat an uncertain result separately from a definite failure. |
| [ADR 033](../../decisions.md#033--give-each-terminal-one-foreground-job-at-a-time), [ADR 041](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill) | No stale keystroke survives a handoff or recovery. |
| [ADR 036](../../decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions) | Rebuild the screen from a complete snapshot, never by replaying writes. |
| [ADR 052](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations), [ADR 065](../../decisions.md#065--keep-window-control-independent-of-renderer-progress), [ADR 072](../../decisions.md#072--keep-the-editor-responsive-during-publication) | A stalled peer must not freeze unrelated work. |
| [ADR 055](../../decisions.md#055--let-providers-group-scoped-grants-for-revocation), [ADR 058](../../decisions.md#058--reject-the-operation-that-would-close-a-circular-wait) | Withdrawal confirms only the access cutoff. Circular waits are refused. |
| [ADR 056](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role), [ADR 061](../../decisions.md#061--contain-repeated-view-failures), [ADR 066](../../decisions.md#066--protect-one-foreground-command-per-terminal) | Reserve capacity for recovery and one foreground command. Contain repeated view failures. |
| [ADR 077](../../decisions.md#077--reconcile-interrupted-editor-saves), [ADR 078](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes) | Reconcile interrupted editor saves and hold storage barriers through shutdown. |
| [Compositor recovery](../../hardware-profiles.md#compositor-failure-recovery), [driver exit](../../hardware-profiles.md#processor-and-platform-requirements) | Keep live clients through compositor failure. Contain a device before reusing it. |

## Recovery limits

- **Editor loss.** The [terminal session](../../decisions.md#079--keep-a-private-recovery-copy-in-each-terminal) keeps one private draft through a stop or crash. Reopen with `edit` in the original context and choose a fresh name to save.
- **Exhaustion.** After a shared service reaches its limit, the surviving boot devices offer [one rebuild per confirmed gesture](../../decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices). In paired guests without a focus link, F12 requests a second prompt and F11 confirms. A terminal view has a separate per-window retry panel. Driver loss has no such fallback.
- **Stalled services.** [Lifecycle tests](../../../../tools/test_lifecycle.py) cover missing acceptance and missing replies at boot and shutdown. The [grid tests](../../../../tools/test_grid.py#L2331) also cover late replies.
- **Storage.** [A fourth provider fault](../../../../tools/test_lifecycle.py) retires the role for this boot. Unaffected volumes remain usable. Power commands still require the barrier of every disk that was in use. Only [confirmed retirement of the dedicated temporary provider](../../decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement) permits omission.

## Missing and open

- **Hangs and drivers.** No general hang detection or driver restart.
- **Repair.** No recovery mode, backup or restore.
- **Session loss.** A host reset or terminal failure can destroy the in-memory recovery copy.

## Related topics

[14 · File systems](../c-data/14-file-systems.md) · [28 · Input](../f-user-facing/28-input.md) · [32 · Service management](32-service-management.md) · [Cross-cutting qualities](../cross-cutting.md)

## Where to look

- **Tests.** [`tools/test_grid.py`](../../../../tools/test_grid.py), [`tools/test_storage.py`](../../../../tools/test_storage.py), [`tools/test_application.py`](../../../../tools/test_application.py), [`shared/store/recovery_test.odin`](../../../../shared/store/recovery_test.odin).
- **Manual.** [Terminal recovery](../../../manual/12-terminal-and-input.md#128-recovery), [Storage failure behaviour](../../../manual/14-storage.md#149-failure-behaviour), [Fault injection](../../../manual/16-testing.md#166-fault-injection), [fatal stop during a save](../../../../tools/test_kernel_stop.py).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:36` for the full list.

**Live**

- [006 · Keep recovery observable](../../decisions.md#006--keep-recovery-observable)
- [013 · Track endpoint ancestry and handle generations](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations)
- [017 · Supervise the shell in init](../../decisions.md#017--supervise-the-shell-in-init)
- [028 · Separate each terminal session from its view](../../decisions.md#028--separate-each-terminal-session-from-its-view)
- [033 · Give each terminal one foreground job at a time](../../decisions.md#033--give-each-terminal-one-foreground-job-at-a-time)
- [035 · Separate exit monitoring from desktop recovery policy](../../decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy)
- [036 · Version terminal snapshots and redraw changed regions](../../decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions)
- [050 · Report each closed endpoint in a wait](../../decisions.md#050--report-each-closed-endpoint-in-a-wait)
- [054 · Construct related grants from one authorized session](../../decisions.md#054--construct-related-grants-from-one-authorized-session)
- [055 · Let providers group scoped grants for revocation](../../decisions.md#055--let-providers-group-scoped-grants-for-revocation)
- [056 · Reserve recovery capacity for each supervised role](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role)
- [058 · Reject the operation that would close a circular wait](../../decisions.md#058--reject-the-operation-that-would-close-a-circular-wait)
- [060 · Activate input after the selected frame](../../decisions.md#060--activate-input-after-the-selected-frame)
- [061 · Contain repeated view failures](../../decisions.md#061--contain-repeated-view-failures)
- [064 · Control foreground work from preparation through completion](../../decisions.md#064--control-foreground-work-from-preparation-through-completion)
- [065 · Keep window control independent of renderer progress](../../decisions.md#065--keep-window-control-independent-of-renderer-progress)
- [066 · Protect one foreground command per terminal](../../decisions.md#066--protect-one-foreground-command-per-terminal)
- [072 · Keep the editor responsive during publication](../../decisions.md#072--keep-the-editor-responsive-during-publication)
- [074 · Recover the latest committed metadata](../../decisions.md#074--recover-the-latest-committed-metadata)
- [076 · Verify document blocks before use](../../decisions.md#076--verify-document-blocks-before-use)
- [078 · Require a live storage barrier before guest power changes](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes)
- [079 · Keep a private recovery copy in each terminal](../../decisions.md#079--keep-a-private-recovery-copy-in-each-terminal)
- [080 · Allow guest power after confirmed temporary provider retirement](../../decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement)
- [081 · Allow one user-requested shell retry in the original terminal](../../decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal)
- [082 · Retry a stopped desktop through the boot devices](../../decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices)
- [083 · Contain session loss to one terminal](../../decisions.md#083--contain-session-loss-to-one-terminal)
- [087 · Present complete images through Virtio-GPU 2D](../../decisions.md#087--present-complete-images-through-virtio-gpu-2d)
- [090 · Keep output staging and commit asynchronous](../../decisions.md#090--keep-output-staging-and-commit-asynchronous)
- [095 · Qualify paired output on a separate persistent candidate](../../decisions.md#095--qualify-paired-output-on-a-separate-persistent-candidate)
- [183 · Keep the terminal editor open on Save](../../decisions.md#183--keep-the-terminal-editor-open-on-save)

**Partial**

- [020 · Use independent filesystem services](../../decisions.md#020--use-independent-filesystem-services)
- [025 · Publish complete saves and preserve volume bindings](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)
- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [034 · Run a dedicated input service per graphical session](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session)
- [037 · Keep init minimal and responsive](../../decisions.md#037--keep-init-minimal-and-responsive)
- [041 · Keep controls responsive when input queues fill](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill)
- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [043 · Publish input status separately from queued keys](../../decisions.md#043--publish-input-status-separately-from-queued-keys)
- [052 · Combine synchronous calls with waitable operations](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations)
- [077 · Reconcile interrupted editor saves](../../decisions.md#077--reconcile-interrupted-editor-saves)
- [085 · Release each buffer after its last use](../../decisions.md#085--release-each-buffer-after-its-last-use)
- [105 · Select windows by lifetime](../../decisions.md#105--select-windows-by-lifetime)
- [106 · Present final pixels from the isolated renderer](../../decisions.md#106--present-final-pixels-from-the-isolated-renderer)
- [107 · Budget protected window buffers on demand](../../decisions.md#107--budget-protected-window-buffers-on-demand)
- [109 · Bound protected allocation and recovery work](../../decisions.md#109--bound-protected-allocation-and-recovery-work)
- [110 · Grant the renderer independent read access to surfaces](../../decisions.md#110--grant-the-renderer-independent-read-access-to-surfaces)
- [111 · Close a window independently of its process](../../decisions.md#111--close-a-window-independently-of-its-process)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)
- [125 · Recover the desktop independently of its layout policy](../../decisions.md#125--recover-the-desktop-independently-of-its-layout-policy)
- [126 · Bind storage to the selected installation](../../decisions.md#126--bind-storage-to-the-selected-installation)
- [127 · Reconcile presentation after window closure](../../decisions.md#127--reconcile-presentation-after-window-closure)
- [128 · Keep window selection independent of layout progress](../../decisions.md#128--keep-window-selection-independent-of-layout-progress)
- [129 · Checkpoint the layout that reached the display](../../decisions.md#129--checkpoint-the-layout-that-reached-the-display)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [132 · Select drivers from approved declarations](../../decisions.md#132--select-drivers-from-approved-declarations)
- [133 · Identify live PCI functions by lifetime](../../decisions.md#133--identify-live-pci-functions-by-lifetime)
- [134 · Keep one security owner per isolation group](../../decisions.md#134--keep-one-security-owner-per-isolation-group)
- [138 · Coordinate resets across affected owners](../../decisions.md#138--coordinate-resets-across-affected-owners)
- [146 · Protect boot storage at command submission](../../decisions.md#146--protect-boot-storage-at-command-submission)
- [148 · Separate driver ownership from coordination](../../decisions.md#148--separate-driver-ownership-from-coordination)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [155 · Preserve independent evidence for each regression case](../../decisions.md#155--preserve-independent-evidence-for-each-regression-case)
- [156 · Recognize a VM disk image by its file and last clean close](../../decisions.md#156--recognize-a-vm-disk-image-by-its-file-and-last-clean-close)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [158 · Keep a spare pointer available on paired Q35](../../decisions.md#158--keep-a-spare-pointer-available-on-paired-q35)
- [159 · Recover the desktop with a standby keyboard](../../decisions.md#159--recover-the-desktop-with-a-standby-keyboard)
- [160 · Identify standby input by a dedicated Q35 port](../../decisions.md#160--identify-standby-input-by-a-dedicated-q35-port)
- [161 · Let the scene controller collect pending targeting questions](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions)
- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [163 · Keep the live command visible during scrollback](../../decisions.md#163--keep-the-live-command-visible-during-scrollback)
- [164 · Acknowledge host input interruptions independently](../../decisions.md#164--acknowledge-host-input-interruptions-independently)
- [165 · Warn outside a failed guest display](../../decisions.md#165--warn-outside-a-failed-guest-display)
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
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [120 · Switch across displayed workspaces](../../decisions.md#120--switch-across-displayed-workspaces)
- [123 · Preserve the place of a minimized tile](../../decisions.md#123--preserve-the-place-of-a-minimized-tile)

**Design**

- [122 · Keep system updates voluntary](../../decisions.md#122--keep-system-updates-voluntary)
- [167 · Use a custom Odin compiler for applications only](../../decisions.md#167--use-a-custom-odin-compiler-for-applications-only)
- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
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

- [136 · Share audio devices while protecting active streams](../../decisions.md#136--share-audio-devices-while-protecting-active-streams)
- [139 · Preserve user choices when audio devices change](../../decisions.md#139--preserve-user-choices-when-audio-devices-change)
- [141 · Isolate audio processing by authority and failure impact](../../decisions.md#141--isolate-audio-processing-by-authority-and-failure-impact)

<!-- /decision-index -->
