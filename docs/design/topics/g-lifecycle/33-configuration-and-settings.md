# 33 · Configuration and settings

[Design by topic](../README.md) › [G · Lifecycle and operations](README.md) · Previous: [32 · Service management](32-service-management.md) · Next: [34 · Software installation and updates](34-software-installation-and-updates.md)

**Status: Not started.** No settings service exists. Only application profile categories and storage placement preferences have recorded rules.

## Overview

Configuration covers system settings (which drive holds what, which services run, network setup) and user preferences (keyboard layout, appearance, defaults). The OS needs a place to store them, a way to change them safely and a way to reset them. On Unix this is mostly text files under `/etc` and in home directories. Other systems use a database such as the Windows registry. A good design also keeps secrets out of ordinary settings and controls who may change what.

## How it works

Nothing runs inside the guest. Configuration happens at build time and on the host:

- **Boot image.** The boot image decides which programs exist ([2 · Boot and startup](../a-kernel-core/02-boot-and-startup.md)).
- **Storage bindings.** [`tools/storage.py`](../../../../tools/storage.py) provisions data images and writes the mount bindings that init reads.
- **Fixed values.** Key repeat timing, terminal size and restart budgets are fixed implementation defaults.

```mermaid
flowchart LR
    subgraph HOST["On the host"]
        mk["make"] --> boot[("Boot image:<br/>which programs exist")]
        st["tools/storage.py"] --> data[("Data images")]
        st --> bind["Mount bindings"]
    end
    subgraph GUEST["In Zosimos"]
        init["Init"] -->|"binds @home, @projects and the rest"| shell["Shell"]
        code["Fixed values in source:<br/>repeat timing, grid size,<br/>restart budgets"]
    end
    boot --> init
    bind --> init
    data --> init
```

Nothing in the guest can change these values while the system runs.

### What a design must decide

These questions are open. No decision has been recorded.

- **System settings.** Where they live, and which service owns each kind.
- **User preferences.** How they reach applications without granting broad access.
- **Change and recovery.** How changes are validated, applied and rolled back.
- **Who may change what.** Administrators and users, once [identity](../d-security/16-identity-and-authentication.md) exists.

## Design decisions

No settings-service decision exists. These records already set boundaries:

| Record | Boundary already set |
|---|---|
| [ADR 037](../../decisions.md#037--keep-init-minimal-and-responsive) | Each subsystem owns its configuration. |
| [ADR 025 · Placement](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) | Allow placement overrides and pins. Changing preferences cannot redirect existing data. |
| [ADR 027 · Private profiles](../../decisions.md#5--private-profiles) | Per-application `@settings` are persistent, backed up by default and independently resettable. Secrets stay out of settings. |
| [ADR 027 · Discovery](../../decisions.md#6--discovery) | Persist each user's default application choices separately by installation. |

## Missing and open

- **Everything.** A settings store, a preferences interface and a system configuration service.

## Related topics

[13 · Storage stack](../c-data/13-storage-stack.md) · [16 · Identity and authentication](../d-security/16-identity-and-authentication.md) · [34 · Software installation and updates](34-software-installation-and-updates.md)

## Where to look

- **Source.** [`tools/storage.py`](../../../../tools/storage.py), [`user/init/storage.odin`](../../../../user/init/storage.odin).
- **Manual.** [Placement and host tools](../../../manual/14-storage.md#148-placement-and-host-tools).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:33` for the full list.

**Live**

- [005 · Give applications narrow handles](../../decisions.md#005--give-applications-narrow-handles)
- [006 · Keep recovery observable](../../decisions.md#006--keep-recovery-observable)
- [021 · Resolve names from granted collections](../../decisions.md#021--resolve-names-from-granted-collections)

**Partial**

- [025 · Publish complete saves and preserve volume bindings](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)
- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [037 · Keep init minimal and responsive](../../decisions.md#037--keep-init-minimal-and-responsive)
- [124 · Adjust windows from the keyboard](../../decisions.md#124--adjust-windows-from-the-keyboard)
- [125 · Recover the desktop independently of its layout policy](../../decisions.md#125--recover-the-desktop-independently-of-its-layout-policy)

**Diagnostic**

- [115 · Switch floating and tiling across the session](../../decisions.md#115--switch-floating-and-tiling-across-the-session)
- [116 · Make tiling policy replaceable](../../decisions.md#116--make-tiling-policy-replaceable)
- [117 · Split a selected pane explicitly](../../decisions.md#117--split-a-selected-pane-explicitly)
- [120 · Switch across displayed workspaces](../../decisions.md#120--switch-across-displayed-workspaces)
- [121 · Maximize one tile and offer monocle separately](../../decisions.md#121--maximize-one-tile-and-offer-monocle-separately)

**Design**

- [122 · Keep system updates voluntary](../../decisions.md#122--keep-system-updates-voluntary)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)

**Tentative**

- [139 · Preserve user choices when audio devices change](../../decisions.md#139--preserve-user-choices-when-audio-devices-change)

<!-- /decision-index -->
