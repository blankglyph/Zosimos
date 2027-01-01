# 20 · Trusted boot and integrity

[Design by topic](../README.md) › [D · Security and isolation](README.md) · Previous: [19 · Exploit mitigations](19-exploit-mitigations.md) · Next: [21 · Auditing](21-auditing.md)

**Status: Not started.** Anyone who can modify the boot volume controls the system.

## Overview

Trusted boot makes sure the machine runs only software it should:

- **Secure boot.** Firmware checks a signature on the bootloader, which checks the kernel, and so on down the chain.
- **Measured boot.** Each stage records a hash of the next in a TPM, so a remote party or a disk-encryption key can depend on exactly what booted.
- **Signed packages and updates.** These extend the chain to applications, so users can tell who published a build.

All three depend on *key management*: who holds signing keys, how they rotate and how a compromised key is revoked.

```mermaid
flowchart TB
    subgraph TODAY["Zosimos today"]
        direction TB
        tf["Firmware"] -->|"no signature check"| tl["Loader"]
        tl -->|"no signature check"| tk["Kernel"]
        tl -->|"CRC32: catches accidents only"| tb["Boot bundle"]
        tb --> ti["Init and services"]
        tp["Package"] -->|"SHA-256 fingerprint,<br/>user approves exact bytes"| tr["Installed app"]
    end
    subgraph GEN["A typical secure boot chain"]
        direction TB
        f["Firmware<br/>holds trusted keys"] -->|"verifies signature"| l["Bootloader"]
        l -->|"verifies signature"| k["Kernel"]
        k -->|"verifies signature"| s["System services"]
        f -.->|"records hashes"| tpm[("TPM")]
    end
```

The left chain is general background. On the right, nothing proves who produced each stage.

## How it works

Two integrity checks exist, and neither is authentication:

- **Boot bundle.** A CRC32 on the boot bundle detects accidental damage, not attacks ([trusted base](../../../manual/15-security-model.md#152-trusted-base)).
- **Packages.** The installer computes a SHA-256 digest of each package. Replacing an installed build shows both fingerprints and requires a fresh `yes`, bound to that exact build ([ADR 075](../../decisions.md#075--bind-update-approval-to-the-exact-build)). The digest identifies the bytes that were checked. It says nothing about who published them.

### What a design must decide

These questions are open. No decision has been recorded.

- **Boot chain.** Which stages verify which, and with whose keys: UEFI secure boot, the loader, the kernel and the boot bundle.
- **Measured boot.** Whether to use it, and what depends on the measurements.
- **Publishers.** How publishers sign packages and how users decide whom to trust. [ADR 027](../../decisions.md#1--identity) requires publisher authority to be verified independently of identifiers.
- **Recovery.** How to recover when a key is lost or compromised.

## Design decisions

No trusted-boot decision exists. These records already set boundaries:

| Record | Boundary already set |
|---|---|
| [ADR 027 · Trust boundary](../../decisions.md#local-package-intake) | A SHA-256 digest identifies the exact bytes checked. Neither the digest nor the application UUID authenticates a publisher. |
| [ADR 027 · Identity](../../decisions.md#1--identity) | Verify publisher authority independently of identifiers. Until then, require explicit replacement approval. |
| [ADR 075](../../decisions.md#075--bind-update-approval-to-the-exact-build) | Bind replacement approval to the exact build fingerprint. Users still need a trustworthy source. |

## Missing and open

- **Everything.** Secure boot, measured boot, signed packages and updates, and key management. Authenticated boot is listed as open in the [known gaps](../../../manual/15-security-model.md#155-known-gaps).

## Related topics

[2 · Boot and startup](../a-kernel-core/02-boot-and-startup.md) · [19 · Exploit mitigations](19-exploit-mitigations.md) · [34 · Software installation and updates](../g-lifecycle/34-software-installation-and-updates.md)

## Where to look

- **Source.** Bundle check in [`loader/main.odin`](../../../../loader/main.odin), package digest in [`shared/application/package.odin`](../../../../shared/application/package.odin), replacement prompt in [`user/shell/confirmation.odin`](../../../../user/shell/confirmation.odin).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:20` for the full list.

**Live**

- [075 · Bind update approval to the exact build](../../decisions.md#075--bind-update-approval-to-the-exact-build)
- [076 · Verify document blocks before use](../../decisions.md#076--verify-document-blocks-before-use)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [126 · Bind storage to the selected installation](../../decisions.md#126--bind-storage-to-the-selected-installation)
- [132 · Select drivers from approved declarations](../../decisions.md#132--select-drivers-from-approved-declarations)
- [146 · Protect boot storage at command submission](../../decisions.md#146--protect-boot-storage-at-command-submission)
- [147 · Preserve the origin of the opened boot volume](../../decisions.md#147--preserve-the-origin-of-the-opened-boot-volume)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)

**Design**

- [122 · Keep system updates voluntary](../../decisions.md#122--keep-system-updates-voluntary)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)

<!-- /decision-index -->
