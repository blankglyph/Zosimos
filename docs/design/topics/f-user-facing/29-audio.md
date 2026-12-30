# 29 · Audio

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [28 · Input](28-input.md) · Next: [30 · Accessibility and internationalization](30-accessibility-and-internationalization.md)

**Status: Tentative.** Nine audio service choices and hardware abstraction remain under discussion. The [recording recovery design](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit) is accepted. Nothing runs yet.

## Topic guide

| Question | Where to look |
|---|---|
| Can a music workstation and a browser share one interface without choosing different audio servers? | [Architecture and the nine tentative decisions](#design-decisions) |
| What do musicians, engineers, application developers and listeners need from the same session? | [Audio stakeholders](#audio-stakeholders) |
| Which channels work together and where does OS control end? | [Hardware, capabilities and control](29-audio/hardware.md) |
| How do keys, pads, pedals and control surfaces reach instruments and applications? | [MIDI and instruments](29-audio/midi.md) |
| What happens to a take, a live show or an exported master if a component fails? | [Recording, performance and production](29-audio/production.md) |
| How soon does a musician hear a note, and does it land in the right place? | [Latency, clocks and diagnostics](29-audio/latency.md) |

## Overview

The goal is for a listener to open a browser while a musician uses a recording application on the same machine. Both should appear in the same system controls. The musician should be able to request precise timing without having to stop desktop audio or connect two competing servers. A DAW can still manage its own tracks, effects and offline rendering.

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

## Audio stakeholders

The [design priorities](../../decisions.md#design-priorities) apply to everyday listening, calls and professional audio production. Consider a band recording a second take over existing tracks. The guitarist hears a live effect, the engineer records the clean inputs and sends a separate mix to the musicians, and a digital audio workstation (DAW) places the new take on the timeline. Halfway through, the guitarist's headphone device disconnects.

| Stakeholder | What matters in this session |
|---|---|
| Musicians and live performers | Can they play in time with the backing track as effects and CPU load change? Can they hear themselves without a distracting second copy or repeated setup between takes? Can they tell immediately when monitoring stops? |
| Recording, mixing and live sound engineers | Can they verify which physical inputs feed each track, isolate headphone and audience mixes, keep alerts out of the show and preserve channel alignment? Can they distinguish a lost monitor from lost recording data and restore the intended routes safely? |
| DAW developers | Can they place an overdub correctly, account for latency once and tell measured timing from estimates? Can they identify which stream changed, mark real gaps and keep recording unaffected tracks without writing a separate backend for each interface? |
| Plugin and virtual instrument developers | Can they align notes and automation to samples, report processing delay and test a missed deadline or restart? Can a failed monitor effect leave the clean recording intact? |
| Audio driver developers | Can they report clock relationships, channel layout, position and uncertainty accurately, including a reset or an unavailable timestamp? Can they test device replacement without an entire studio setup? |
| Everyday listeners and callers | Do ordinary applications still work without configuration? Can a call stay private and a tutorial continue playing on an independent route? |

These are design questions. A take can sound right in the headphones yet land late on the DAW timeline. Compare the monitored sound, recorded samples and the information available to diagnose a fault.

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

The [system-wide timing policy](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately) allows a reservation for a particular stage, such as the mixer. A maximum delay from guitar input to headphone output needs separate qualification of the entire path. The audio implementation and its scheduling choices remain tentative.

### Moving audio samples

Suppose a game sends audio to headphones and a recorder. If the recorder stops reading, the proposed design limits how much audio it can hold. The headphones keep playing. When the recorder falls behind far enough to lose samples, it receives a gap report.

The first transport to evaluate is a bounded copy into storage prepared for each stream. The same application interface could later support handing off completed blocks or using a circular buffer dedicated to a stream. The [current mapping rules](../../../../kernel/memory_object_test.odin) prevent a reader and writer from mapping one object at the same time. A continuously shared ring would need additional protection.

### Synchronizing devices

Two devices set to 48 kHz can advance at slightly different rates. The proposed system would relate both sample counters to monotonic time. In the [recording session above](#audio-stakeholders), it could adapt playback to the headphones while keeping the recorded samples unchanged. Losing only the headphones should interrupt monitoring and leave independent capture running. Losing the recording interface could leave a gap that the DAW needs to identify.

### What a design must decide

- **Hardware.** Which combinations of ports, channels, clocks and controls can a device support? Which parts of a [physical signal path](29-audio/hardware.md#where-control-ends) can the OS protect?
- **Musical events.** How should live and scheduled [MIDI events](29-audio/midi.md) share timing with audio while remaining usable on their own?
- **Routing.** How do conflicting preferences resolve? How does the system recognize a returning device and prevent unintended playback during a switch?
- **Negotiation.** How are requests bounded and encoded? What happens if cancellation or device loss races with activation?
- **Transport.** Which bulk transfer mechanism should accompany the current 512-byte [message payloads](../../../../shared/abi/abi.odin)? When do handoffs or rings justify their complexity?
- **Clocks.** How should the system estimate drift from noisy timestamps, communicate uncertainty and establish alignment again after a reset?
- **Timing.** How should the scheduler account for dependencies and changing costs? Which hardware and workloads can sustain a verified timing bound?
- **Authority.** How does the system enforce session boundaries and prevent new samples reaching a revoked client through effects, pending transfers or shared buffers? When does an application update require fresh approval?
- **Isolation and recovery.** What does a separate worker cost under load? How does the engine reject late results and resume after a processor or device fails?

## Design decisions

These are the first nine audio discussions in order. Their ADR numbers come from the system-wide [decision index](../../../manual/17-design-decisions.md). The tenth discussion, [hardware abstraction](29-audio/hardware.md), has no selection yet.

- [ADR 135 · Shared audio graph](../../decisions.md#135--share-one-audio-graph-across-desktop-and-professional-workloads) proposes one graph for desktop and professional use.
- [ADR 136 · Device sharing](../../decisions.md#136--share-audio-devices-while-protecting-active-streams) proposes sharing by default and reserving only the resources that need exclusive use.
- [ADR 137 · Stream negotiation](../../decisions.md#137--negotiate-audio-streams-through-one-native-interface) proposes one interface for simple playback, purpose-based defaults and ordered configurations.
- [ADR 139 · Routing](../../decisions.md#139--preserve-user-choices-when-audio-devices-change) proposes default, preferred and fixed routes with privacy protection on device loss.
- [ADR 140 · Capture and privacy](../../decisions.md#140--limit-audio-capture-to-authorized-sources-and-lifetimes) proposes temporary access to selected sources with trusted indicators and controls.
- [ADR 141 · Processing and failures](../../decisions.md#141--isolate-audio-processing-by-authority-and-failure-impact) proposes isolating effects according to their access and the consequences of failure.
- [ADR 143 · Scheduling](../../decisions.md#143--protect-time-sensitive-audio-with-bounded-cpu-reservations) proposes ordinary scheduling where sufficient and bounded CPU reservations for demanding paths.
- [ADR 144 · Buffer transport](../../decisions.md#144--use-one-audio-buffer-lifecycle-across-transports) proposes one buffer lifecycle with bounded copies as the baseline.
- [ADR 145 · Clock synchronization](../../decisions.md#145--relate-independent-audio-clocks-to-a-common-timeline) proposes relating independent audio clocks to monotonic time and correcting drift selectively.

[ADR 187 · Recording recovery](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit) separately selects immutable segments and an atomic project index. See [Keeping a recording](29-audio/production.md#keeping-a-recording).

## Missing and open

Drivers, mixing, routing, capture and application support are all unimplemented. Audio is [outside the released system](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope) and the v0.2.0 milestone.

## Related topics

[5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md) · [9 · Time](../a-kernel-core/09-time.md) · [10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [17 · Access control](../d-security/17-access-control.md)

## Where to look

The [clock](../../../../kernel/clock.odin), [driver resource checks](../../../../shared/drivers/resources_test.odin) and [memory mapping tests](../../../../kernel/memory_object_test.odin) illustrate supporting mechanisms. They do not exercise an audio device.

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:29` for the full list.

**Partial**

- [138 · Coordinate resets across affected owners](../../decisions.md#138--coordinate-resets-across-affected-owners)
- [142 · Reserve device resources before activation](../../decisions.md#142--reserve-device-resources-before-activation)

**Design**

- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)

**Tentative**

- [135 · Share one audio graph across desktop and professional workloads](../../decisions.md#135--share-one-audio-graph-across-desktop-and-professional-workloads)
- [136 · Share audio devices while protecting active streams](../../decisions.md#136--share-audio-devices-while-protecting-active-streams)
- [137 · Negotiate audio streams through one native interface](../../decisions.md#137--negotiate-audio-streams-through-one-native-interface)
- [139 · Preserve user choices when audio devices change](../../decisions.md#139--preserve-user-choices-when-audio-devices-change)
- [140 · Limit audio capture to authorized sources and lifetimes](../../decisions.md#140--limit-audio-capture-to-authorized-sources-and-lifetimes)
- [141 · Isolate audio processing by authority and failure impact](../../decisions.md#141--isolate-audio-processing-by-authority-and-failure-impact)
- [143 · Protect time-sensitive audio with bounded CPU reservations](../../decisions.md#143--protect-time-sensitive-audio-with-bounded-cpu-reservations)
- [144 · Use one audio buffer lifecycle across transports](../../decisions.md#144--use-one-audio-buffer-lifecycle-across-transports)
- [145 · Relate independent audio clocks to a common timeline](../../decisions.md#145--relate-independent-audio-clocks-to-a-common-timeline)

<!-- /decision-index -->
