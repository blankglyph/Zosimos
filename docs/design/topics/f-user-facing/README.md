# F · User-facing

[Design by topic](../README.md) · Previous group: [E · Running programs](../e-programs/README.md) · Next group: [G · Lifecycle and operations](../g-lifecycle/README.md)

What a person sees and touches. The v0.1.0 release is a keyboard-driven graphical terminal, so the terminal and keyboard paths are far ahead of graphics, pointer input, audio and accessibility. Statuses use the [legend in the topic index](../README.md#status-labels).

| # | Topic | Status | In brief |
|---|---|---|---|
| 26 | [Console, terminal and shell](26-console-terminal-and-shell.md) | Implemented | Two supervised graphical terminals. No scrollback or resizing. |
| 27 | [Graphics stack](27-graphics-stack.md) | Partial | Software compositor with two fixed windows. Window management in diagnostics only. No GPU acceleration. |
| 28 | [Input](28-input.md) | Partial | Virtual keyboard through a dedicated input service. Pointer in diagnostics only. US layout only. |
| 29 | [Audio](29-audio.md) | Tentative | Shared audio, [hardware](29-audio/hardware.md), [MIDI](29-audio/midi.md), [production](29-audio/production.md) and [latency](29-audio/latency.md). Nothing runs yet. |
| 30 | [Accessibility and internationalization](30-accessibility-and-internationalization.md) | Not started · Partial | No accessibility. Unicode text designed, ASCII in use. |
| 31 | [Sessions and multi-user](31-sessions-and-multi-user.md) | Not started | One user, one graphical session. |
