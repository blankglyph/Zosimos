# 30 · Accessibility and internationalization

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [29 · Audio](29-audio.md) · Next: [31 · Sessions and multi-user](31-sessions-and-multi-user.md)

**Status: Not started** for accessibility. **Partial** for international text: the design covers Unicode text, but the running system is ASCII only.

## Overview

**Accessibility** lets people with different abilities use the system. It covers:

- Screen readers, which need to know what is on screen and where focus is.
- Magnification, high contrast and adjustable text size.
- Full keyboard operation, switch access and voice control.

**Internationalization** lets the system work in any language. It covers:

- Unicode text.
- Scripts that need *shaping*, where letters change form by context, such as Arabic and Devanagari.
- Right-to-left and bidirectional layout.
- Keyboard layouts and input methods for languages with thousands of characters.
- Translated interfaces and locale conventions such as dates and numbers.

## How it works

**Accessibility.** Nothing runs yet.

**Text model.** The design is fuller than what runs ([ADR 030](../../decisions.md#030--support-grid-and-flowing-terminal-sessions)):

- Terminals keep UTF-8 in logical order.
- Edits use *extended grapheme clusters*, so a letter with combining accents moves as one unit. For example, one visible `é` can be two Unicode code points:

  ```text
  On screen:    é                      one character, one caret step
  Code points:  U+0065  U+0301         e, then a combining acute accent
  UTF-8 bytes:  65      CC 81          three bytes in storage
  ```

  Backspace must remove all three bytes together, or the accent would be left on the previous letter.
- Prompt direction is isolated from program output.
- Selection maps visual glyphs back to the original text.
- Zosimos owns grid placement, paragraph layout, font matching and hit testing. A HarfBuzz shaper sits behind a replaceable interface ([ADR 032](../../decisions.md#032--keep-text-layout-native-and-the-shaper-replaceable)).

**What runs.** The shell and editor accept printable ASCII. The terminal draws a bitmap ASCII font and validates UTF-8 on each WRITE. File names are byte-exact UTF-8 ([ADR 021](../../decisions.md#021--resolve-names-from-granted-collections)). The input service has one US layout. The [shaping diagnostic](../../../../tools/test_terminal_shaping.py) runs HarfBuzz on complete single-script lines in a separate image.

### What a design must decide

These questions are open. No decision has been recorded.

- **Assistive tools.** How a screen reader learns what each application shows, and how that access is authorized separately from ordinary input. [HW-14](../../hardware-profiles.md#window-focus-and-keyboard-input) requires separate authorization.
- **Locale.** How locale and language preferences reach applications.
- **Input methods.** How text composition integrates with the input service.

## Design decisions

| Record | Choice |
|---|---|
| [Design priorities](../../decisions.md#design-priorities) | Consider accessibility, responsiveness and predictability in ordinary use and during failures. |
| [HW-14 keyboard](../../hardware-profiles.md#window-focus-and-keyboard-input) | Keep accessibility, remote viewing and input injection separately authorized. Offer committed text from composition. |
| [ADR 021](../../decisions.md#021--resolve-names-from-granted-collections) | File names are byte-exact UTF-8. |
| [ADR 030](../../decisions.md#030--support-grid-and-flowing-terminal-sessions) | Preserve UTF-8 in logical order. Use extended grapheme clusters as editing boundaries. Make decorative ligatures optional. |
| [ADR 032](../../decisions.md#032--keep-text-layout-native-and-the-shaper-replaceable) | Shape contextual runs with a replaceable shaper. Zosimos owns line breaking, bidirectional layout, fallback and hit testing. |
| [HW-10](../../hardware-profiles.md#graphics-and-display) | Scale each display independently. |

## Missing and open

- **Accessibility.** No screen reader, zoom or contrast settings.
- **Text input.** No other keyboard layouts or input methods.
- **Localization.** No locales or translations.
- **Layout.** No bidirectional layout or font fallback in the running system.

## Related topics

[26 · Console, terminal and shell](26-console-terminal-and-shell.md) · [27 · Graphics stack](27-graphics-stack.md) · [28 · Input](28-input.md)

## Where to look

- **Source.** [`shared/shape/`](../../../../shared/shape/), [`user/harfbuzz/`](../../../../user/harfbuzz/), [`user/compositor/keymap.odin`](../../../../user/compositor/keymap.odin).
- **Manual.** [The session's text model](../../../manual/12-terminal-and-input.md#123-the-sessions-text-model), [The terminal diagnostic](../../../manual/12-terminal-and-input.md#129-the-terminal-diagnostic).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:30` for the full list.

**Live**

- [021 · Resolve names from granted collections](../../decisions.md#021--resolve-names-from-granted-collections)
- [065 · Keep window control independent of renderer progress](../../decisions.md#065--keep-window-control-independent-of-renderer-progress)
- [073 · Page directory listings with optional literal filters](../../decisions.md#073--page-directory-listings-with-optional-literal-filters)
- [183 · Keep the terminal editor open on Save](../../decisions.md#183--keep-the-terminal-editor-open-on-save)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [030 · Support grid and flowing terminal sessions](../../decisions.md#030--support-grid-and-flowing-terminal-sessions)
- [034 · Run a dedicated input service per graphical session](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session)
- [113 · Keep partially visible windows reachable](../../decisions.md#113--keep-partially-visible-windows-reachable)
- [114 · Adapt resize feedback while waiting for content](../../decisions.md#114--adapt-resize-feedback-while-waiting-for-content)
- [119 · Switch individual windows in activation order](../../decisions.md#119--switch-individual-windows-in-activation-order)
- [124 · Adjust windows from the keyboard](../../decisions.md#124--adjust-windows-from-the-keyboard)
- [128 · Keep window selection independent of layout progress](../../decisions.md#128--keep-window-selection-independent-of-layout-progress)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [180 · Use an immediate-mode API with selectively retained state](../../decisions.md#180--use-an-immediate-mode-api-with-selectively-retained-state)
- [181 · Select a replacement before resolving unsaved work](../../decisions.md#181--select-a-replacement-before-resolving-unsaved-work)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [HW-10 · Graphics, resolution, memory](../../hardware-profiles.md#accepted-choices)
- [HW-14 · Display server and compositor, recovery, focus, keyboard, input service placement](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [032 · Keep text layout native and the shaper replaceable](../../decisions.md#032--keep-text-layout-native-and-the-shaper-replaceable)
- [118 · Link floating windows only by request](../../decisions.md#118--link-floating-windows-only-by-request)
- [120 · Switch across displayed workspaces](../../decisions.md#120--switch-across-displayed-workspaces)

**Design**

- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

**Tentative**

- [139 · Preserve user choices when audio devices change](../../decisions.md#139--preserve-user-choices-when-audio-devices-change)

<!-- /decision-index -->
