# Tests

Run these commands from the repository root, one at a time. Suites share `build/`.

| Command | Use it to |
|---|---|
| `make list-tests` | Find suites, their machine requirements and their place in the functional report. |
| `make -j1 test-packages` | Check the standard Odin packages and boot archive on the host. |
| `make -j1 test-host` | Run those checks plus headless input, build and reporting tests without booting a guest. |
| `make -j1 test-system` | Exercise the paired desktop, recovery and saved data after restart in QEMU. |

## Host checks

| Command | Checks |
|---|---|
| `make test-present-input` | [Presenter input](host/test_present_input.c) with scripted events and a simulated clock. Run `build/test-present-input repeat-close` to isolate one case. |
| `python3 -B tests/host/test_build.py` | [Incremental builds](host/test_build.py) using disposable targets and Make dry runs. |
| `python3 -B tests/host/test_input_dispatch.py` | [Input delivery](host/test_input_dispatch.py), scrollback and wheel ordering at different batch sizes. |
| `python3 -B tests/host/test_input_interrupt.py` | [Input interruptions](host/test_input_interrupt.py), cancellation and recovery after focus loss. |
| `make test-input-reverse` | [Keyboard-first recovery](host/test_input_reverse.py) with a spare pointer and an interrupted F12 press. |

The input replays assemble temporary Odin packages. The dispatch replay adds the [scrollback cases](fixtures/compositor/scrollback_test.odin). The keyboard-first replay combines the [recovery cases](fixtures/compositor/reverse_recovery.odin) with a [scripted transport](fixtures/transport/reverse_transport.odin). Run these through the commands above.

## Where a test belongs

- Put standalone checks that run on the development machine in `tests/host/`. Keep the headers, libraries and programs they exercise in their own packages.
- Keep Odin unit tests beside their package in `*_test.odin`. Guard host-only code with the appropriate build condition.
- Extend an existing guest scenario through its harness in [tools](../tools/). For a feature change, check the [normal user journey and shared baseline](../docs/manual/16-testing.md#whole-system-testing) on the same revision.

See [Adding tests](../docs/manual/16-testing.md#167-adding-tests) for Make targets and [decision coverage](../CONTRIBUTING.md#maintaining-the-map) for source and test links.
