# 29 · Audio

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [28 · Input](28-input.md) · Next: [30 · Accessibility and internationalization](30-accessibility-and-internationalization.md)

**Status: Tentative.** The graph and device sharing policy remain open to revision. No implementation.

## Overview

An audio system plays and records sound. Its parts are:

- **Drivers** for sound hardware such as Intel HD Audio, USB audio or virtual devices.
- **A mixing service** that combines streams from several applications and applies per-application volume.
- **Routing** between speakers, headphones and microphones.
- **An application interface.**

Audio is a real-time problem. If the next buffer is not ready in time, the user hears a glitch, so scheduling latency matters. Microphone access is also a privacy concern that needs explicit permission and a visible indicator.

This general picture shows a typical audio path. None of it exists in Zosimos yet.

```mermaid
flowchart LR
    a1["Music player"] --> mix["Mixer service<br/>combines streams,<br/>per-app volume"]
    a2["Call app"] --> mix
    mix --> drv["Audio driver"]
    drv --> spk[("Speakers or headphones")]
    mic[("Microphone")] --> drv2["Audio driver"]
    drv2 -.->|"only with explicit permission"| a2
```

## How it works

Nothing runs yet. The proposed design connects applications, processors and devices in one graph. For example, a browser could submit audio in large blocks while a guitar effect processes smaller blocks for live monitoring. Both feed the same headphones. The output needs samples from both paths on time, even if the browser wakes less often.

### Sharing a device

Suppose a podcast is recording at 48 kHz and a second application asks for 96 kHz on the same interface. If the interface has one clock and switching it would interrupt the podcast, the proposed policy protects the recording. The second application could accept 48 kHz if it only prefers 96 kHz. If it requires 96 kHz at the device, Zosimos would explain the conflict. The user could choose another suitable device or wait until the recording ends.

### What a design must decide

- **Negotiation.** How do applications express acceptable configurations and learn which one they received? What happens if the user cancels or the device changes during negotiation?
- **Routing.** Which streams need protection and who may change their connections? How should Zosimos restore routes after exclusive use?
- **Timing and transport.** How do processing groups exchange samples and meet deadlines? The [scheduler](../a-kernel-core/05-cpu-scheduling.md) is best effort and [message payloads](../../../../shared/abi/abi.odin) hold 512 bytes.
- **Authority.** How does the user grant, see and revoke microphone or application capture?
- **Isolation and recovery.** Where do mixing, effects and device control run? What keeps unrelated streams playing when a participant stalls, exits or loses its device?

## Design decisions

- [ADR 135 · Shared audio graph](../../decisions.md#135--share-one-audio-graph-across-desktop-and-professional-workloads) proposes one graph for desktop and professional use.
- [ADR 136 · Device sharing](../../decisions.md#136--share-audio-devices-while-protecting-active-streams) proposes sharing by default and reserving only the resources that need exclusive use.

## Missing and open

Drivers, mixing, routing, capture and application support are all unimplemented. Audio is [outside the released system](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope) and the v0.2.0 milestone.

## Related topics

[5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md) · [10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [17 · Access control](../d-security/17-access-control.md)
