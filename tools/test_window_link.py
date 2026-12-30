"""Script the launcher relay and check the real VM-scoped output notification pipe."""
from collections import deque
from contextlib import contextmanager, redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
import subprocess
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import interactive
import mvp_vm


class End:
    def __init__(self, events, name, messages=(), broken=None):
        self.events, self.name = events, name
        self.messages = deque(messages)
        self.replies = []
        self.broken = broken
        self.closed = False

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        if not self.closed:
            self.closed = True
            self.events.append((self.name, "closed"))

    def fileno(self):
        return 10

    def recv(self, n):
        assert n == 1
        return bytes([self.messages.popleft()]) if self.messages else b""

    def sendall(self, data):
        if data[0] == self.broken:
            raise BrokenPipeError
        self.replies.append(data[0])
        self.events.append((self.name, "reply", data[0]))


class Channel(End):
    """Each read consumes a scripted step. A timeout retains the outstanding byte."""
    def __init__(self, events):
        super().__init__(events, "wire")
        self.due = None
        self.reads = deque()
        self.prefix = deque()

    def settimeout(self, seconds):
        assert seconds == 3

    def sendall(self, data):
        assert len(data) == 1 and self.due is None, "overlapping exchanges"
        self.due = data[0]
        self.events.append(("request", self.due))

    def recv(self, n):
        if self.due is None:
            assert self.prefix and n > 1
            return self.prefix.popleft()
        assert n == 1 and self.reads, "recovery exceeded read budget"
        answer = self.reads.popleft()
        if answer is None:
            self.events.append(("timeout", self.due))
            raise TimeoutError
        self.events.append(("read", answer))
        if (answer == self.due or (self.due & 3 == 0 and answer in (self.due + 32, self.due + 64))
                or (self.due in (0xe0, 0xe8, 0xec) and answer == (self.due | 0x10))):
            self.due = None
        return bytes([answer])


class WindowLinkTests(unittest.TestCase):
    def setUp(self):
        self.events = []
        self.channel = Channel(self.events)
        self.vm = Mock()
        self.vm.wait.side_effect = subprocess.TimeoutExpired("vm", .25)
        self.vm.poll.return_value = None
        self.session = interactive.Session(self.vm, Path("private"), self.channel)
        self.link = self.session.link
        self.link.started = True
        self.idle = self.lost = False
        self.enterContext(patch.object(interactive, "select", SimpleNamespace(select=self.ready)))
        self.enterContext(patch.object(interactive, "time", SimpleNamespace(monotonic=lambda: 10)))
        self.enterContext(patch.object(interactive, "display_monitor", self.monitor))

    def ready(self, read, write, error, timeout=None):
        if read == [self.session.watch]:
            return (read if self.lost else []), [], []
        result = []
        if self.channel.prefix or self.idle:
            result.append(self.channel)
        if len(read) == 2:
            if not self.idle:
                result.append(read[0])
            self.idle = False
        return result, [], []

    @contextmanager
    def monitor(self, _):
        def command(cmd):
            self.events.append(("monitor", cmd))
            if cmd == "query-status":
                return {"running": True, "status": "running"}
        yield command

    def relay(self, name, messages, *answers, broken=None):
        client = End(self.events, name, messages, broken)
        self.channel.reads.extend(answers)
        self.link.relay(client, End(self.events, name + "-display"))
        self.assertTrue(client.closed)
        self.assertFalse(self.channel.reads)
        return client.replies

    def before(self, a, b):
        self.assertIn(a, self.events)
        self.assertIn(b, self.events)
        self.assertLess(self.events.index(a), self.events.index(b), self.events)

    def timeout(self):
        self.assertEqual(self.relay("old", [3, 5], 135, None), [3])
        self.assertEqual(self.link.pending, b"\x94")
        self.assertNotIn(("old-display", "closed"), self.events)

    def test_old_result_cannot_grant_fresh_room(self):
        self.timeout()
        self.assertEqual(self.relay("new", [3, 4], 212, 143, 160, 151), [3, 20])
        self.before(("read", 212), ("request", 143))
        self.before(("read", 143), ("old-display", "closed"))
        self.before(("old-display", "closed"), ("new", "reply", 3))
        self.before(("read", 160), ("new", "reply", 20))
        self.before(("read", 151), ("new-display", "closed"))

    def test_capture_requires_explicit_matched_permission(self):
        self.assertEqual(self.relay("window", [3, 6, 7, 7, 6], 135, 0xf0, 0xfc, 0xe8, 0xe0, 155),
                         [3, 6, 7, 23, 22])
        self.assertNotIn(("request", 0xf4), self.events)

    def test_capture_reply_cannot_cross_replacement(self):
        self.assertEqual(self.relay("old", [3, 6], 135, None), [3])
        self.assertEqual(self.relay("new", [3, 6], 0xf0, 143, 0xe0, 151), [3, 22])
        self.before(("read", 0xf0), ("request", 143))

    def test_room_or_previous_renewal_cannot_grant_capture(self):
        self.assertEqual(self.relay("wrong", [3, 6, 7], 135, 0xf0, 0xf8), [3, 6])
        self.assertEqual(self.link.pending, b"\xec")
        self.assertEqual(self.relay("room", [3], 0x84), [])
        self.assertEqual(self.link.pending, b"\xec")

    def test_no_grant_before_reset_or_on_wrong_source(self):
        self.timeout()
        self.assertEqual(self.relay("early", [4]), [])
        self.assertEqual(self.relay("wrong", [3], 144), [])
        self.assertEqual(self.link.pending, b"\x94")
        self.assertNotIn(("request", 143), self.events)
        self.assertEqual(self.relay("ok", [3], 148, 143, 147), [3])
        self.before(("read", 143), ("old-display", "closed"))

    def test_unanswered_reset_across_replacements(self):
        self.assertEqual(self.relay("old", [3], 135, None), [3])
        self.assertEqual(self.link.pending, b"\x8b")
        for name, reply in (("silent", None), ("wrong", 139 + 32)):
            self.assertEqual(self.relay(name, [3], reply), [])
            self.assertIn((name + "-display", "closed"), self.events)
            self.assertNotIn(("old-display", "closed"), self.events)
        self.assertEqual(self.relay("new", [3], 139, 143, 147), [3])
        self.before(("read", 139), ("request", 143))
        self.before(("read", 143), ("new", "reply", 3))
        self.assertEqual(self.events.count(("old-display", "closed")), 1)

    def test_new_window_after_clean_cancellation_still_needs_reset(self):
        self.assertEqual(self.relay("old", [3], 135, 139), [3])
        self.assertEqual(self.relay("early", [5]), [])
        self.assertEqual(self.relay("ok", [3, 5], 143, 132, 151), [3, 5])
        self.before(("read", 143), ("request", 132))

    def test_presenter_vanished_after_reply(self):
        self.assertEqual(self.relay("old", [3, 5], 135, 148, 143, broken=5), [3])
        self.before(("read", 148), ("request", 143))
        self.before(("read", 143), ("old-display", "closed"))
        self.assertIsNone(self.link.pending)

    def test_idle_late_response_and_fresh_reset(self):
        self.timeout()
        self.idle = True
        self.assertEqual(self.relay("new", [3], 148, 143, 147, 151), [3])
        self.before(("old-display", "closed"), ("request", 147))
        self.before(("read", 147), ("new", "reply", 3))

    def test_firmware_drain_and_independent_sources(self):
        self.channel.prefix.extend([b"boot", b"\xf4"])
        self.assertEqual(self.relay("live", [3, 5, 1, 4, 66], 135, 212, 141, 128, 214, 155),
                         [3, 37, 1, 4, 66])
        self.assertTrue(self.link.started)
        self.assertEqual(self.link.prefix, 0)
        self.assertIsNone(self.link.pending)

    def test_window_context_must_transfer_the_real_handle(self):
        local, peer, client = [End(self.events, n) for n in ("display", "peer", "client")]
        server = End(self.events, "server", [3, 5])
        self.channel.reads.extend([135, None])
        ui = Mock()
        ui.poll.return_value = 1
        thread = Mock()
        thread.start.side_effect = lambda: self.link.relay(server, local)
        with patch.object(interactive.socket, "socketpair", side_effect=[(local, peer), (client, server)]), \
                patch.object(interactive.threading, "Thread", return_value=thread), \
                patch("interactive.subprocess.Popen") as spawn, patch("interactive.status", return_value=["10"]):
            spawn.return_value.__enter__.return_value = ui
            with interactive.window(Path("test"), session=self.session):
                pass
        thread.join.assert_called_once()
        self.assertFalse(local.closed)
        self.assertTrue(peer.closed and server.closed and client.closed)
        self.channel.reads.extend([148, 143])
        self.assertFalse(self.session.finished(ui))
        self.before(("read", 143), ("display", "closed"))
        self.before(("display", "closed"), ("monitor", "stop"))

    def test_bounded_park_and_resume(self):
        self.timeout()
        self.session.relay = Mock()
        self.channel.reads.append(None)
        self.assertFalse(self.session.finished(Mock()))
        self.assertEqual(self.events.count(("timeout", 148)), 2)
        self.assertIn(("monitor", "stop"), self.events)
        self.assertNotIn(("old-display", "closed"), self.events)
        self.assertEqual(self.relay("next", [3], 148, 143, 147), [3])
        self.before(("read", 143), ("old-display", "closed"))

    def test_output_loss_does_not_park_or_clear_warning(self):
        self.timeout()
        self.session.watch = 12
        self.session.relay = Mock()
        self.lost = True
        for name in ("warning", "reopened"):
            self.channel.reads.append(None)
            self.assertFalse(self.session.finished(Mock()))
            self.assertTrue(self.session.output_stopped())
            self.assertEqual(self.relay(name, []), [])
        self.assertNotIn(("monitor", "stop"), self.events)
        self.vm.terminate.assert_not_called()
        self.assertNotIn(("old-display", "closed"), self.events)

    def test_display_warning_survives_retry_and_eof(self):
        self.timeout()
        self.lost = True
        self.session.relay = Mock()
        expired = subprocess.TimeoutExpired("vm", .25)
        self.vm.wait.side_effect = [expired, expired, 0]
        self.channel.reads.extend([None, None])
        warnings = StringIO()
        with patch("interactive.machine") as machine, patch("interactive.window") as window, \
                patch.object(self.session, "connect") as connect, \
                patch("builtins.input", side_effect=EOFError), \
                redirect_stdout(StringIO()), redirect_stderr(warnings):
            machine.return_value.__enter__.return_value = self.session
            window.return_value.__enter__.return_value = (Mock(), Mock())
            self.assertTrue(interactive.run(Path("test"), [], Path("presenter-gtk"), watch=12))
        self.assertEqual(connect.call_count, 2)
        self.assertIn("Reopening the display warning", warnings.getvalue())
        self.assertIn("Display stopped. VM still running.", warnings.getvalue())
        self.assertNotIn(("monitor", "stop"), self.events)
        self.vm.terminate.assert_not_called()
        self.vm.wait.assert_called_with()

    def test_warning_latches_while_parking(self):
        # The independent channel can signal while the stop is in flight.
        self.session.watch = 12
        running = True

        def transition(cmd):
            nonlocal running
            self.events.append(cmd)
            if cmd == "query-status":
                return {"running": running, "status": "running" if running else "paused"}
            if cmd == "stop":
                self.lost = True
                running = False
            if cmd == "cont":
                running = True

        with patch("interactive.display_monitor") as monitor:
            monitor.return_value.__enter__.return_value = transition
            self.session.park()
            self.session.park()
        self.assertEqual(self.events, ["query-status", "stop", "query-status", "cont", "query-status"])
        self.assertTrue(self.session.output_stopped())

    def test_reset_timeout_during_cleanup(self):
        self.timeout()
        self.session.relay = Mock()
        self.channel.reads.extend([148, None])
        self.assertFalse(self.session.finished(Mock()))
        self.assertEqual(self.link.pending, b"\x8f")
        self.assertNotIn(("old-display", "closed"), self.events)
        self.assertEqual(self.relay("next", [3], 143, 147, 151), [3])
        self.before(("read", 143), ("request", 147))
        self.before(("read", 147), ("next", "reply", 3))

    def test_lost_ack_on_shutdown_and_forced_exit(self):
        for forced in (False, True):
            with self.subTest(forced=forced), redirect_stderr(StringIO()):
                self.events.clear()
                device = End(self.events, "device")

                @contextmanager
                def process(*args, **kwargs):
                    yield self.vm
                    self.events.append(("vm", "reaped"))

                self.vm.reset_mock()
                self.vm.poll.return_value = None if forced else 0
                self.vm.wait.side_effect = None
                self.vm.wait.return_value = 0
                self.channel = Channel(self.events)
                with patch.object(interactive.socket, "socketpair", return_value=(self.channel, device)), \
                        patch("interactive.subprocess.Popen", process), \
                        interactive.machine(Path("private"), ["-display", "gtk"]) as session:
                    self.link = session.link
                    self.link.started = True
                    self.timeout()
                    if not forced:
                        self.assertTrue(session.finished(Mock()))
                self.assertEqual(self.vm.terminate.call_count, int(forced))
                self.before(("vm", "reaped"), ("old-display", "closed"))
                self.assertEqual(self.events.count(("old-display", "closed")), 1)

    def test_poweroff_during_cleanup(self):
        self.timeout()
        self.session.relay = Mock()
        self.vm.poll.return_value = 0
        self.assertTrue(self.session.finished(Mock()))
        self.assertNotIn(("monitor", "stop"), self.events)


class PauseTests(unittest.TestCase):
    def setUp(self):
        vm = Mock()
        vm.poll.return_value = None
        vm.wait.side_effect = subprocess.TimeoutExpired("vm", .25)
        self.vm = vm
        self.commands = []
        self.resumed = threading.Event()
        self.state = "prelaunch"
        self.fail = False
        self.session = interactive.Session(vm, Path("test"))
        self.session.watch, self.observe = self.enterContext(mvp_vm.output_watch([]))
        self.enterContext(patch.object(interactive, "display_monitor", self.monitor))
        self.errors = self.enterContext(redirect_stderr(StringIO()))
        self.addCleanup(self.session.stop_listener)
        self.session.resume()
        self.assertEqual(self.commands, ["cont"])
        self.commands.clear()
        self.resumed.clear()

    @contextmanager
    def monitor(self, _):
        def command(name):
            if name == "query-status":
                return {"running": self.state == "running", "status": self.state}
            self.commands.append(name)
            if name == "stop":
                self.state = "paused"
            elif name == "cont":
                if self.fail:
                    raise OSError("monitor unavailable")
                self.state = "running"
                self.resumed.set()
            else:
                raise AssertionError(name)
        yield command

    def notify(self):
        self.observe(mvp_vm.OUTPUT_STOPPED)
        self.assertTrue(self.session.output_stopped())
        if self.session._listener:
            thread, _ = self.session._listener
            thread.join(timeout=3)
            self.assertFalse(thread.is_alive())

    def test_terminal_warning_cannot_resume_a_parked_vm(self):
        self.session.park()
        self.observe(mvp_vm.EXCEPTION)
        thread, _ = self.session._listener
        thread.join(timeout=3)
        self.assertFalse(thread.is_alive())
        self.session.resume()
        self.assertEqual(self.commands, ["stop"])
        self.assertIn("interrupted", self.session.warning_state())

    def test_late_warning_during_manual_reconnect_prompt(self):
        @contextmanager
        def unavailable(*args, **kwargs):
            if self.commands:
                raise OSError("no window")
            yield Mock(), Mock()

        def at_prompt(prompt):
            self.assertEqual(self.commands, ["stop"])
            self.notify()
            self.assertTrue(self.resumed.is_set())
            self.vm.wait.side_effect = None
            self.vm.wait.return_value = 0
            raise EOFError

        with patch.object(interactive, "machine") as machine, patch.object(interactive, "window", unavailable), \
                patch.object(self.session, "connect"), patch("builtins.input", at_prompt), redirect_stdout(StringIO()):
            machine.return_value.__enter__.return_value = self.session
            self.assertTrue(interactive.run(Path("test"), [], Path("presenter-gtk"), watch=self.session.watch))
        self.assertEqual(self.commands, ["stop", "cont"])
        self.assertIn("without input", self.errors.getvalue())
        self.vm.terminate.assert_not_called()

    def test_late_warning_and_new_attachment_resume_once(self):
        self.session.park()
        self.assertTrue(self.session._listener)
        self.notify()
        self.session.resume()
        self.notify()
        self.assertEqual(self.commands, ["stop", "cont"])
        self.assertEqual(self.session.warning_state(), "Display stopped. VM still running.")

    def test_new_attachment_wins_then_operator_pauses(self):
        self.session.park()
        self.session.resume()
        self.state = "paused"
        self.notify()
        self.assertEqual(self.commands, ["stop", "cont"])
        self.assertEqual(self.session.warning_state(), "Display stopped. VM paused.")

    def test_no_ownership_of_existing_pause(self):
        self.state = "paused"
        self.session.park()
        self.notify()
        self.session.resume()
        self.assertEqual(self.commands, [])
        self.assertEqual(self.state, "paused")

    def test_failure_to_resume_keeps_pause_and_reports_it(self):
        self.session.park()
        self.fail = True
        self.notify()
        self.assertIn("Could not confirm VM resume", self.errors.getvalue())
        self.assertEqual(self.session.warning_state(), "Display stopped. VM paused.")
        self.fail = False
        self.session.resume()
        self.assertTrue(self.resumed.is_set())

    def test_vm_error_is_not_a_reconnect_pause(self):
        self.session.park()
        self.state = "io-error"
        self.notify()
        self.assertEqual(self.commands, ["stop"])
        self.assertIn("unknown", self.session.warning_state())

    def test_listener_retires_without_a_warning(self):
        self.session.park()
        thread, _ = self.session._listener
        self.session.stop_listener()
        self.assertFalse(thread.is_alive())
        self.notify()
        self.assertEqual(self.commands, ["stop"])


if __name__ == "__main__":
    unittest.main()
