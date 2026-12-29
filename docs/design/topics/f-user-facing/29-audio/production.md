# Recording, performance and production

[Topic 29 · Audio](../29-audio.md) · [Hardware](hardware.md) · [MIDI](midi.md) · [Latency](latency.md)

**Open questions.** These examples explore the [tentative audio decisions](../29-audio.md#design-decisions). The workflow questions remain open. [Recording recovery](#keeping-a-recording) has an accepted design.

## One session from rehearsal to export

A digital audio workstation (DAW) records the clean guitar input while the performer hears an amplifier effect. The engineer sends a click to the drummer and a separate mix to the audience. A browser plays a tutorial during rehearsal. The DAW later exports the individual parts and final master.

| Stage | What could go wrong? | Refinement under discussion |
|---|---|---|
| Setup | Seven of eight microphones open before a clock conflict blocks the last one. | Could [stream negotiation](../29-audio.md#opening-a-stream) prepare required streams together, identify optional monitors and refuse an incomplete setup before recording? |
| Live show | Headphones disappear. A click or notification reaches the audience. | Could [routing](../29-audio.md#routing-active-streams) restrict both sources and destinations, including physical channel roles, while unrelated playback continues? |
| Overdub | The performer hears the right timing, yet the DAW places the take early. | Could [clock reports](../29-audio.md#synchronizing-devices) state where a delay was measured, which correction was applied and when it changed? |
| Export | A compressor fails. Bypassing it keeps a live show going but changes the master. | Should [failure handling](../29-audio.md#processing-and-failures) distinguish an approved live fallback from a failed offline render? |

## Who owns the work?

The shared graph could connect applications and devices while the DAW manages its own project, tracks, virtual instruments, automation and private effects. A plugin host needs to discover and isolate processors, restore saved state and account for processing delay. Which responsibilities belong in common OS services? Which stay with the host? How should an external hardware effect that requires real-time playback participate in an export?

## Keeping a recording

Losing the headphone feed, missing input samples and failing to save data are separate failures. A recorder needs to distinguish samples received, gaps by channel and time, and audio known to be durable. What survives a full disk, a crash or an uncertain write? How can a project be reopened on another machine with missing plugins or different channel assignments?

**Accepted design, implementation pending.** [ADR 187](../../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit) keeps immutable segments with channel, timing and gap information. A single atomic index identifies the selected edit. If power fails while recording a new solo, reopen the verified edit and offer any additional verified audio separately. Releasing an [audio buffer](../29-audio.md#moving-audio-samples) alone cannot establish that a take was saved.

[Incremental file revisions](../../../decisions.md#188--pursue-atomic-incremental-file-revisions) could eventually hold the project in one document if healthy segments remain independently recoverable.
