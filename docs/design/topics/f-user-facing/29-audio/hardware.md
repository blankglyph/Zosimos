# Audio hardware, capabilities and control

[Topic 29 · Audio](../29-audio.md) · [MIDI and instruments](midi.md) · [Production](production.md) · [Latency](latency.md)

**Open question · Audio discussion 10.** How should an application discover what a device can do, which combinations work now and which parts of a route Zosimos can protect? No hardware model has been selected or implemented.

## One device, several functions

Imagine an interface with microphone and instrument inputs, a headphone mix, main outputs, MIDI ports and an internal mixer. A computer might be able to stream samples and play notes while the mixer remains accessible only on the front panel. A single “supported” label would hide this distinction.

| Information | Example question for the driver or service |
|---|---|
| Physical device and current connection | Is this still the interface that the engineer selected? |
| Functions and ports | Which inputs, outputs, MIDI ports, meters, gain controls and mixer functions are available? |
| Valid combinations | Does selecting a higher sample rate remove optical ADAT channels? Do inputs and outputs share a clock or reset? |
| Current state | Is the external clock locked? Is the singer hearing a direct hardware feed, a software return or both? |
| Permission | Can this application play, capture a particular source or change a setting that affects other users of the interface? |
| Protection | Can the system prevent another source reaching a specified output for the whole session? |

Device support, present availability and permission answer different questions. A DAW needs to distinguish an unsupported mode from a busy clock, denied access or a disconnected device.

## Candidate device model

One option is to expose only playable and recordable endpoints. Another is to describe the internal wiring of each interface in detail. A third would keep named ports and describe only the constraints and controls that affect the requested operation. A device could start with a stereo pair and add information about an onboard mixer when a suitable driver is available.

In the third model, the application could request “eight inputs at 96 kHz and a stereo monitor pair” as a unit. The driver would report valid combinations and limitations. The audio service would check resources, current state and the caller's grants before activating the requested mode. Listing a channel would grant no right to read it. Hardware discovery and mixer control would stay outside the routine sample and event path.

## Where control ends

This example shows why a software route alone cannot describe a physical mix. Arrows follow the signal. The interface can send a microphone to headphones locally while the computer also receives it.

```mermaid
flowchart LR
    subgraph box["Audio interface"]
        mic["Microphone input"] --> mix["Onboard mixer"]
        mix --> phones["Headphones"]
        mix --> ret["Mixed loopback input"]
    end
    mic --> rec["DAW clean recording"]
    daw["DAW playback"] --> mix
    ret --> app["Authorized recorder"]
```

Three levels of assurance are under discussion for **each claimed property of a path**.

| Level | Meaning | Example |
|---|---|---|
| Enforced | Zosimos or a trusted hardware mechanism can prevent a violation while the claim is active. | Only the selected application feeds a protected software output. |
| Observable | The system can read the state, but another actor may change it. | A front-panel switch can redirect the headphone mix. |
| Unknown | The system lacks reliable information beyond a boundary. | A device exposes USB channels but hides its internal patching. |

Keep permission to change a setting separate from these levels. A driver may set and read a switch that a person can still move at any time. An indicator could say “Microphone access blocked for apps” while direct monitoring continues. A request to capture one application cannot be satisfied by handing out a hardware loopback feed containing other sources.

## Changes during a session

An engineer sends a click only to performers. If a device can redirect it to the audience before Zosimos learns of the change, a notification arrives too late to prevent disclosure. The design question is whether the engineer can use a path with stronger isolation or must explicitly manage the hardware. Ordinary playback may remain usable even when a protected route is unavailable.

On a mode change, loss of clock lock or reconnect, which claims are still valid? How should stale replies be rejected? Which independent streams can continue? See [device lifetimes](../../../decisions.md#133--identify-live-pci-functions-by-lifetime), [shared resets](../../../decisions.md#138--coordinate-resets-across-affected-owners) and [resource admission](../../../decisions.md#142--reserve-device-resources-before-activation).

## Driver support

Candidate approaches include standard USB Audio and MIDI class drivers, approved extensions for onboard controls, and dedicated drivers for proprietary streaming protocols. A USB controller can serve [many devices](../../b-hardware/10-device-discovery-and-drivers.md#controllers-with-many-devices). Its driver needs to distinguish a music interface from unrelated keyboards and disks. A composite instrument can expose several independently usable functions.

Integrated audio, HDMI and DisplayPort, PCIe, Thunderbolt, wireless and network audio each need their own evidence. A connector or product name alone establishes neither compatibility nor latency. The [hardware profiles](../../../hardware-profiles.md#moving-an-installation) describe the wider portability requirements. No audio hardware is qualified.
