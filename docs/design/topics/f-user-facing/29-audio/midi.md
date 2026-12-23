# MIDI, controllers and instruments

[Topic 29 · Audio](../29-audio.md) · [Hardware](hardware.md) · [Production](production.md) · [Latency](latency.md)

**Open questions.** Zosimos has no MIDI implementation or selected event protocol.

## What travels over a connection?

A keyboard can send a note to a virtual instrument. The instrument produces audio for the headphones. Playing a hardware synthesizer over MIDI is a different case. Hearing its own sound also requires an audio return, such as its analog outputs connected to an interface.

| Path | Examples | Design question |
|---|---|---|
| Performance | Keys, velocity, drum pads, pedals, pitch, aftertouch and per-note expression | Can a performer keep playing while another window has keyboard focus? |
| Control surface | Faders, transport buttons, LEDs and displays | Can a DAW exchange feedback without sending control traffic to the instrument or creating an echo loop? |
| Configuration | Presets, device discovery and manufacturer-specific System Exclusive messages | Which operations need separate authorization? Can large transfers delay a note release? |
| Sequencing | Virtual application ports, external instruments, MIDI Clock and MIDI Time Code | How do tempo, transport position and scheduled events relate to sample time? |

## Compatibility and timing

Open topics include USB MIDI 1.0 and 2.0, legacy DIN bridges, Bluetooth Low Energy MIDI, MIDI Polyphonic Expression (MPE), Universal MIDI Packets (UMP), groups, capability inquiry (MIDI-CI), profiles and property exchange. A controller may expose separate performance and DAW ports. How should older applications retain useful access without silently discarding expression or resolution?

Live input needs prompt delivery with the best available timestamp and its origin. A sequencer can send events ahead of time. What can be cancelled on stop, seek or device replacement? How does a host place a note inside a processing block and report an event that arrived too late?

## Loss and recovery

If a controller disconnects with the sustain pedal down, how can the system release its voices without silencing another performer on the same synth? How should it report lost events, stop queued work from reaching a replacement and explain when a disconnected external instrument may still be sounding?
