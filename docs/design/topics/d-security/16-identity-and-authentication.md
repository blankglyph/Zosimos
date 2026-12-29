# 16 · Identity and authentication

[Design by topic](../README.md) › [D · Security and isolation](README.md) · Previous: [15 · Networking](../c-data/15-networking.md) · Next: [17 · Access control](17-access-control.md)

**Status: Not started.** Everything runs on behalf of one local user, with no login.

## Overview

*Identity* answers "who is using this machine". *Authentication* proves it, with a password, a security key, biometrics or a stored credential. In Unix-like systems each process carries a user ID, and every file permission check compares against it. A related piece is *credential storage*: a protected place for passwords, keys and tokens that applications need without seeing other applications' secrets.

Zosimos authorizes operations with capabilities rather than user IDs ([17 · Access control](17-access-control.md)). Identity therefore cannot work the way it does in Unix, and how it should work is still to be decided.

## How it works

Nothing runs yet. The system starts directly into one user's session. Installation records include a local owner field ([ADR 027](../../decisions.md#durable-personal-registration)), but nothing checks it against a signed-in user.

### What a design must decide

These questions are open. No decision has been recorded.

- **Identity and capabilities.** How identity maps to capabilities, for example which grants a signed-in session starts with and which services consult identity at all.
- **Login.** Where login runs and what it holds before and after authentication.
- **Credentials.** How a credential service stores secrets and grants each application access to only its own.
- **Locking.** How screen locking interacts with focus, input and running programs.
- **Shared machines.** How data of two people on one machine is separated, including installations and private profiles.

## Design decisions

No identity decision exists. These records already set boundaries:

| Record | Boundary already set |
|---|---|
| [ADR 031](../../decisions.md#031--freeze-the-v010-mvp) | v0.1.0 is a single-user system. |
| [ADR 027 · Scope](../../decisions.md#2--scope) | Start with one local user and personal installations. Machine-wide installations need explicit management authority. A launch grant conveys no management rights. |
| [ADR 027 · Private profiles](../../decisions.md#5--private-profiles) | Plan a separate credential service with explicit access. Keep secrets out of settings. |
| [Compositor recovery](../../hardware-profiles.md#compositor-failure-recovery) | Preserve the lock state across compositor failure. |

## Missing and open

- **Everything.** User accounts, login, credential storage and screen locking. Multiple users and authentication are outside v0.1.0 ([manual 18.6](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope)).

## Related topics

[17 · Access control](17-access-control.md) · [31 · Sessions and multi-user](../f-user-facing/31-sessions-and-multi-user.md) · [33 · Configuration and settings](../g-lifecycle/33-configuration-and-settings.md)

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:16` for the full list.

**Live**

- [031 · Freeze the v0.1.0 MVP](../../decisions.md#031--freeze-the-v010-mvp)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)

**Tentative**

- [140 · Limit audio capture to authorized sources and lifetimes](../../decisions.md#140--limit-audio-capture-to-authorized-sources-and-lifetimes)

<!-- /decision-index -->
