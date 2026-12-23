# 15 · Networking

[Design by topic](../README.md) › [C · Data](README.md) · Previous: [14 · File systems](14-file-systems.md) · Next: [16 · Identity and authentication](../d-security/16-identity-and-authentication.md)

**Status: Not started.** No decision and no implementation.

## Overview

Networking lets a machine exchange data with others. A typical stack has these layers:

- **Network interface drivers** for Ethernet, Wi-Fi or virtual NICs.
- **A protocol stack.** IP moves packets between machines. TCP gives reliable streams and UDP gives datagrams.
- **An application interface**, traditionally *sockets*.
- **Configuration and naming.** DHCP for addresses, DNS to turn names into addresses.
- **Protection.** Firewalls decide which traffic is allowed.

Microkernels usually run the protocol stack as one or more user-space services. Some systems give each application its own stack library.

This general picture shows the usual layers. None of them exists in Zosimos yet, and where each would run is undecided.

```mermaid
flowchart TB
    app["Application"] --> api["Application interface<br/>such as sockets"]
    api --> tcp["TCP or UDP<br/>reliable streams or datagrams"]
    tcp --> ip["IP<br/>addressing and routing"]
    ip --> drv["Network driver"]
    drv --> nic[("Network card")]
    dns["DNS resolver<br/>names to addresses"] -.-> api
    fw["Firewall<br/>which traffic is allowed"] -.-> ip
```

## How it works

Nothing runs yet.

### What a design must decide

These questions are open. No decision has been recorded.

- **Where the stack runs.** One shared service, one per interface or a library in each application, and how a fault in it is contained.
- **Network authority.** How network access is granted as capabilities: which program may open which connections or listen on which ports, and how that is revoked.
- **The interface.** How the native interface looks, given that Zosimos defines resources through operations and explicit grants rather than file descriptors.
- **Moving packet data.** How packets move between driver, stack and application without excessive copying, since IPC messages hold 512 bytes ([7 · IPC](../a-kernel-core/07-inter-process-communication.md)).
- **Remote access.** How remote desktop access fits, which is recorded as a separate decision.

## Design decisions

No networking decision exists. These records already set boundaries:

| Record | Boundary already set |
|---|---|
| [Project policy](../../decisions.md#project-policy) | A file interface or a networked display model is never a prerequisite for an unrelated service. |
| [ADR 052](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations) | A specialized bulk transport needs a demonstrated workload before it is added. |
| [Compositor recovery](../../hardware-profiles.md#compositor-failure-recovery) | Remote access remains a separate decision. |

## Missing and open

- **Everything.** Network drivers, a protocol stack, a native socket-equivalent API, DNS, firewalling, Wi-Fi and Bluetooth. All are outside v0.1.0 ([manual 18.6](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope)).

## Related topics

[7 · Inter-process communication](../a-kernel-core/07-inter-process-communication.md) · [10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [17 · Access control](../d-security/17-access-control.md) · [34 · Software installation and updates](../g-lifecycle/34-software-installation-and-updates.md)

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:15` for the full list.

**Partial**

- [052 · Combine synchronous calls with waitable operations](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations)

**Design**

- [122 · Keep system updates voluntary](../../decisions.md#122--keep-system-updates-voluntary)

<!-- /decision-index -->
