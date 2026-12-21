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
| The paired display driver exits | After a single device reset attempt, another unrecoverable display failure parks input. The last image may still say **Focused**. F12 requires a working display service. | Durable saves on disk |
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
- **Exhaustion.** After a shared service reaches its limit, the surviving boot devices offer [one rebuild per fresh F12 gesture](../../decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices). A terminal view has a separate per-window retry panel. Driver loss has no such fallback.
- **Stalled services.** [Lifecycle tests](../../../../tools/test_lifecycle.py) cover missing acceptance and missing replies at boot and shutdown. The [grid tests](../../../../tools/test_grid.py#L2215) also cover late replies.
- **Storage.** [A fourth provider fault](../../../../tools/test_lifecycle.py) retires the role for this boot. Unaffected volumes remain usable. Power commands still require every disk barrier. Only [confirmed retirement of the dedicated temporary provider](../../decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement) permits omission.

## Missing and open

- **Hangs and drivers.** No general hang detection or driver restart.
- **Repair.** No recovery mode, backup or restore.
- **Session loss.** A host reset or terminal failure can destroy the in-memory recovery copy.

## Related topics

[14 · File systems](../c-data/14-file-systems.md) · [28 · Input](../f-user-facing/28-input.md) · [32 · Service management](32-service-management.md) · [Cross-cutting qualities](../cross-cutting.md)

## Where to look

- **Tests.** [`tools/test_grid.py`](../../../../tools/test_grid.py), [`tools/test_storage.py`](../../../../tools/test_storage.py), [`tools/test_application.py`](../../../../tools/test_application.py), [`shared/store/recovery_test.odin`](../../../../shared/store/recovery_test.odin).
- **Manual.** [Terminal recovery](../../../manual/12-terminal-and-input.md#128-recovery), [Storage failure behaviour](../../../manual/14-storage.md#149-failure-behaviour), [Fault injection](../../../manual/16-testing.md#166-fault-injection).
