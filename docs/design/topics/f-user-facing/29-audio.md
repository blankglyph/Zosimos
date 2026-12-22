# 29 · Audio

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [28 · Input](28-input.md) · Next: [30 · Accessibility and internationalization](30-accessibility-and-internationalization.md)

**Status: Tentative.** The graph, sharing policy, stream interface, routing and capture permissions remain open to revision. No implementation.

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

### Opening a stream

Under the proposal, a browser could open playback with defaults. A game could request low latency. A recorder could list acceptable combinations of channel count and sample rate in order of preference. All three would use the same interface and learn which settings are active.

A recorder could preview the choices before the user presses Record. A call might start on the same device in the meantime. Zosimos would check again at activation, select an acceptable configuration that protects the call or explain why recording cannot start. A preview holds no resources.

### Routing active streams

Under the proposal, choosing speakers as the default would move ordinary playback. A game could prefer headphones and use an approved fallback. A studio recorder could stay fixed to one interface and report a gap if it disappears.

If a headset loses power during a private call, Zosimos would suspend playback unless the user had approved a fallback. It would stop capture from the lost microphone. The user could see the desired route, the actual state and why audio stopped. Choosing speakers would leave microphone access unchanged.

### Capture and privacy

Suppose you let a recorder capture a game and then start a private call. Under the proposal, you could hear both through the same headphones while the recorder continued to receive only the game. Recording the microphone or the whole eligible mix would require separate approval.

Access would normally expire with the authorized activity. A system indicator would show which applications are capturing which sources. Muting the microphone would temporarily block live microphone audio. Stopping capture would end the selected session. Revoking access would also remove the corresponding remembered approval. The system would report any delay in confirming the cutoff.

### What a design must decide

- **Routing.** How do conflicting preferences resolve? How does the system recognize a returning device and prevent unintended playback during a switch?
- **Negotiation.** How are requests bounded and encoded? What happens if cancellation or device loss races with activation?
- **Timing and transport.** How do processing groups exchange samples and meet deadlines? The [scheduler](../a-kernel-core/05-cpu-scheduling.md) is best effort and [message payloads](../../../../shared/abi/abi.odin) hold 512 bytes.
- **Authority.** How does the system enforce session boundaries and prevent new samples reaching a revoked client through effects, pending transfers or shared buffers? When does an application update require fresh approval?
- **Isolation and recovery.** Where do mixing, effects and device control run? What keeps unrelated streams playing when a participant stalls, exits or loses its device?

## Design decisions

- [ADR 135 · Shared audio graph](../../decisions.md#135--share-one-audio-graph-across-desktop-and-professional-workloads) proposes one graph for desktop and professional use.
- [ADR 136 · Device sharing](../../decisions.md#136--share-audio-devices-while-protecting-active-streams) proposes sharing by default and reserving only the resources that need exclusive use.
- [ADR 137 · Stream negotiation](../../decisions.md#137--negotiate-audio-streams-through-one-native-interface) proposes one interface for simple playback, purpose-based defaults and ordered configurations.
- [ADR 139 · Routing](../../decisions.md#139--preserve-user-choices-when-audio-devices-change) proposes default, preferred and fixed routes with privacy protection on device loss.
- [ADR 140 · Capture and privacy](../../decisions.md#140--limit-audio-capture-to-authorized-sources-and-lifetimes) proposes temporary access to selected sources with trusted indicators and controls.

## Missing and open

Drivers, mixing, routing, capture and application support are all unimplemented. Audio is [outside the released system](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope) and the v0.2.0 milestone.

## Related topics

[5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md) · [10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [17 · Access control](../d-security/17-access-control.md)
