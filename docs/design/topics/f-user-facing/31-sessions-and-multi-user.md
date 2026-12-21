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

Init starts one graphical session at boot. That session has one input service, one compositor, one desktop supervisor and two terminal sessions. There is no login, lock screen or second user.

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
