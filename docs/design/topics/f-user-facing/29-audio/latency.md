# Audio latency, clocks and diagnostics

[Topic 29 · Audio](../29-audio.md) · [Hardware](hardware.md) · [MIDI](midi.md) · [Production](production.md)

**Open questions.** There are no measured audio latencies or approved targets for Zosimos.

## Which delay matters?

| User question | What to compare |
|---|---|
| How soon do I hear a drum hit? | Physical pad contact to analog output through a defined virtual instrument. Include controller scanning and event transport. |
| How long does the software guitar effect take? | Analog input through the host to analog output. Compare the direct hardware monitor separately. Running both can produce a delayed second copy. |
| Does the sequencer play an external synth on time? | Requested time, actual MIDI transmission and the synth's audible response. Distinguish delay on the cable from delay in the instrument. |
| Did the DAW place the overdub correctly? | A known signal against its recorded position and the relative alignment of all channels. Identify corrections already applied. |
| Do the picture and sound stay together? | Media timestamps, actual output delay and display presentation over time. Video playback and interactive games may need different policies. |

## Intervals, drift and load

At 48 kHz, a block of 64 frames spans about 1.33 ms. Several blocks can be queued. A device's USB transfer interval, the engine's processing interval and the delay a musician hears can all differ. A shorter block leaves less time to finish each cycle. Which settings stay reliable while a drive records, a camera shares the USB bus and a synthesizer plays a dense chord?

Independent sample clocks can drift even at the same nominal rate. When a clean recording must remain unconverted, can the monitor branch alone adapt? How do clock resets, late observations and changes in external synchronization affect timestamps? See [system time](../../a-kernel-core/09-time.md) and [audio clock synchronization](../29-audio.md#synchronizing-devices).

## Diagnostics

An engineer needs the active rate, channel layout, buffer depth, clock source and lock, conversion, and the affected path and time of any gap. Developers need to distinguish late events, bus errors, starvation, full queues and slow effects without collecting private samples. Report typical delay, variation, rare long delays, missed events and dropouts with the exact device, firmware, connection and workload. An average alone can hide an intermittent stall.

The [current scheduler](../../a-kernel-core/05-cpu-scheduling.md) is best effort. The [tentative CPU reservations](../29-audio.md#scheduling-under-load) would address only part of the delay.
