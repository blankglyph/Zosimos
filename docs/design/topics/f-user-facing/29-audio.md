# 29 · Audio

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [28 · Input](28-input.md) · Next: [30 · Accessibility and internationalization](30-accessibility-and-internationalization.md)

**Status: Not started.** No decision and no implementation.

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

Nothing runs yet.

### What a design must decide

These questions are open. No decision has been recorded.

- **Mixing and routing.** Where they run, and how a stalled application is kept from glitching others.
- **Data transport.** How audio buffers move between applications, the mixer and the driver, since messages are copied and limited to 512 bytes.
- **Latency.** What timing guarantees audio needs from the scheduler, which today is best-effort round robin ([5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md)).
- **Recording.** How microphone and capture permission is granted, shown and revoked.

## Design decisions

No audio decision exists. Audio is outside v0.1.0 ([manual 18.6](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope)).

## Missing and open

- **Everything.** Drivers, mixing, routing and an application interface.

## Related topics

[5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md) · [10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [17 · Access control](../d-security/17-access-control.md)
