# 31 · Sessions and multi-user

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [30 · Accessibility and internationalization](30-accessibility-and-internationalization.md) · Next: [32 · Service management](../g-lifecycle/32-service-management.md)

**Status: Not started.** One person uses one graphical session with no login.

## Overview

A *user session* is everything one person runs after signing in: their desktop, their applications and their access to their own data. Multi-user systems support:

- Several accounts, with separation between them.
- Fast user switching and a lock screen.
- Remote sessions over the network.

Each session needs its own input routing, display and grants, and nothing from one session should leak into another.

In other topics, *terminal session* means one terminal's text state ([26 · Console, terminal and shell](26-console-terminal-and-shell.md)). It is not a user session.

## How it works

Init starts one graphical session at boot. That session has one input service, one compositor, one desktop supervisor and two terminal sessions. The persistent paired desktop can add one installed window application. There is no login, lock screen or second user.

```mermaid
flowchart TB
    kbd[("Keyboard")] --> in
    subgraph GS["The one graphical session, started at boot"]
        in["Input service"]
        comp["Compositor"]
        desk["Desktop supervisor"]
        subgraph T2["Terminal 2"]
            s2["Terminal session"] --- sh2["Shell"]
        end
        subgraph T1["Terminal 1"]
            s1["Terminal session"] --- sh1["Shell"]
        end
    end
    comp --> disp[("Display")]
```

An open question for multi-user support is which of these parts a second signed-in person would need separately, and which could be shared safely.

### What a design must decide

These questions are open. No decision has been recorded.

- **Starting a session.** How a session starts after login, and which grants it begins with ([16 · Identity and authentication](../d-security/16-identity-and-authentication.md)).
- **Separation.** How two people's data, installations and private profiles are separated on one machine.
- **Locking.** How locking suspends input and protects screen contents while programs keep running.
- **Remote access.** How remote sessions are authorized and isolated.

## Design decisions

No user-session decision exists. These records already set boundaries:

| Record | Boundary already set |
|---|---|
| [ADR 031](../../decisions.md#031--freeze-the-v010-mvp) | v0.1.0 is a single-user system. |
| [ADR 027 · Scope](../../decisions.md#2--scope) | Personal installations by default. Machine-wide installations need management authority. |
| [HW-14 keyboard](../../hardware-profiles.md#window-focus-and-keyboard-input) | Give each group of devices used by one person an independent target. Start with one group. |
| [Compositor recovery](../../hardware-profiles.md#compositor-failure-recovery) | Preserve the lock state across compositor failure. Remote access is a separate decision. |

## Missing and open

- **Everything.** Login, multiple users, a lock screen, user switching and remote access. Multiple users and remote access are outside v0.1.0 ([manual 18.6](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope)).

## Related topics

[16 · Identity and authentication](../d-security/16-identity-and-authentication.md) · [27 · Graphics stack](27-graphics-stack.md) · [28 · Input](28-input.md)

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:31` for the full list.

**Live**

- [028 · Separate each terminal session from its view](../../decisions.md#028--separate-each-terminal-session-from-its-view)
- [031 · Freeze the v0.1.0 MVP](../../decisions.md#031--freeze-the-v010-mvp)
- [079 · Keep a private recovery copy in each terminal](../../decisions.md#079--keep-a-private-recovery-copy-in-each-terminal)
- [083 · Contain session loss to one terminal](../../decisions.md#083--contain-session-loss-to-one-terminal)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [034 · Run a dedicated input service per graphical session](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session)
- [040 · Bind input generations to authorized targets](../../decisions.md#040--bind-input-generations-to-authorized-targets)
- [105 · Select windows by lifetime](../../decisions.md#105--select-windows-by-lifetime)
- [119 · Switch individual windows in activation order](../../decisions.md#119--switch-individual-windows-in-activation-order)
- [125 · Recover the desktop independently of its layout policy](../../decisions.md#125--recover-the-desktop-independently-of-its-layout-policy)
- [129 · Checkpoint the layout that reached the display](../../decisions.md#129--checkpoint-the-layout-that-reached-the-display)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [HW-10 · Graphics, resolution, memory](../../hardware-profiles.md#accepted-choices)
- [HW-14 · Display server and compositor, recovery, focus, keyboard, input service placement](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [115 · Switch floating and tiling across the session](../../decisions.md#115--switch-floating-and-tiling-across-the-session)
- [120 · Switch across displayed workspaces](../../decisions.md#120--switch-across-displayed-workspaces)
- [123 · Preserve the place of a minimized tile](../../decisions.md#123--preserve-the-place-of-a-minimized-tile)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

**Tentative**

- [135 · Share one audio graph across desktop and professional workloads](../../decisions.md#135--share-one-audio-graph-across-desktop-and-professional-workloads)
- [136 · Share audio devices while protecting active streams](../../decisions.md#136--share-audio-devices-while-protecting-active-streams)
- [139 · Preserve user choices when audio devices change](../../decisions.md#139--preserve-user-choices-when-audio-devices-change)
- [140 · Limit audio capture to authorized sources and lifetimes](../../decisions.md#140--limit-audio-capture-to-authorized-sources-and-lifetimes)

<!-- /decision-index -->
