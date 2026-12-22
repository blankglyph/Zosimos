# 29 · Audio

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [28 · Input](28-input.md) · Next: [30 · Accessibility and internationalization](30-accessibility-and-internationalization.md)

**Status: Tentative.** All audio design choices remain open to revision. No implementation.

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

### Processing and failures

The proposed engine would mix streams without waiting indefinitely for an effect. If a guitar effect stalled, the listener could still hear a browser tutorial through the same headphones. Whether the guitar goes silent or continues without the effect would depend on the fallback approved for that path. If a call requires a voice mask, the system would withhold unprocessed speech.

Independent third-party effects would normally run in separate workers. Sharing a worker would require compatible access, trust, timing and recovery needs, plus a measured benefit. Two effects that run at the same rate may still need separate workers if only one may read a microphone.

### Scheduling under load

The proposal lets a music player buffer ahead while a live guitar effect and the mixer receive protected CPU time when needed. If another effect would put the recording at risk, the system could offer a less demanding configuration for the new effect or explain why it cannot run.

At 48 kHz, 64 frames span about 1.33 ms. That interval describes the audio in one block. The delay between playing a note and hearing it back also depends on capture, processing, scheduling and output. A CPU reservation alone cannot guarantee that delay. The [current scheduler](../a-kernel-core/05-cpu-scheduling.md) remains best effort.

### Moving audio samples

Suppose a game sends audio to headphones and a recorder. If the recorder stops reading, the proposed design limits how much audio it can hold. The headphones keep playing. When the recorder falls behind far enough to lose samples, it receives a gap report.

The first transport to evaluate is a bounded copy into storage prepared for each stream. The same application interface could later support handing off completed blocks or using a circular buffer dedicated to a stream. The [current mapping rules](../../../../kernel/memory_object_test.odin) prevent a reader and writer from mapping one object at the same time. A continuously shared ring would need additional protection.

### What a design must decide

- **Routing.** How do conflicting preferences resolve? How does the system recognize a returning device and prevent unintended playback during a switch?
- **Negotiation.** How are requests bounded and encoded? What happens if cancellation or device loss races with activation?
- **Transport.** Which bulk transfer mechanism should accompany the current 512-byte [message payloads](../../../../shared/abi/abi.odin)? When do handoffs or rings justify their complexity?
- **Clocks.** How should streams stay aligned when devices run at slightly different rates? What happens if conversion is forbidden or a reference clock disappears?
- **Timing.** How should the scheduler account for dependencies and changing costs? Which hardware and workloads can sustain a verified timing bound?
- **Authority.** How does the system enforce session boundaries and prevent new samples reaching a revoked client through effects, pending transfers or shared buffers? When does an application update require fresh approval?
- **Isolation and recovery.** What does a separate worker cost under load? How does the engine reject late results and resume after a processor or device fails?

## Design decisions

- [ADR 135 · Shared audio graph](../../decisions.md#135--share-one-audio-graph-across-desktop-and-professional-workloads) proposes one graph for desktop and professional use.
- [ADR 136 · Device sharing](../../decisions.md#136--share-audio-devices-while-protecting-active-streams) proposes sharing by default and reserving only the resources that need exclusive use.
- [ADR 137 · Stream negotiation](../../decisions.md#137--negotiate-audio-streams-through-one-native-interface) proposes one interface for simple playback, purpose-based defaults and ordered configurations.
- [ADR 139 · Routing](../../decisions.md#139--preserve-user-choices-when-audio-devices-change) proposes default, preferred and fixed routes with privacy protection on device loss.
- [ADR 140 · Capture and privacy](../../decisions.md#140--limit-audio-capture-to-authorized-sources-and-lifetimes) proposes temporary access to selected sources with trusted indicators and controls.
- [ADR 141 · Processing and failures](../../decisions.md#141--isolate-audio-processing-by-authority-and-failure-impact) proposes isolating effects according to their access and the consequences of failure.
- [ADR 143 · Scheduling](../../decisions.md#143--protect-time-sensitive-audio-with-bounded-cpu-reservations) proposes ordinary scheduling where sufficient and bounded CPU reservations for demanding paths.
- [ADR 144 · Buffer transport](../../decisions.md#144--use-one-audio-buffer-lifecycle-across-transports) proposes one buffer lifecycle with bounded copies as the baseline.

## Missing and open

Drivers, mixing, routing, capture and application support are all unimplemented. Audio is [outside the released system](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope) and the v0.2.0 milestone.

## Related topics

[5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md) · [9 · Time](../a-kernel-core/09-time.md) · [10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [17 · Access control](../d-security/17-access-control.md)
