"""Q35 failures that must leave unrelated work able to finish."""
import os
import tempfile
import time
from pathlib import Path
from unittest.mock import patch

from bundle import BUILD, make_image
from storage import GRID_APPS, GRID_DEVICES, prepare_display
from test_display import boot, configure_q35, monitor
from test_grid import recovery_panel, terminal_grid, editor_caret, BANNER, DRAFT_NOTICE, PROMPT, RECOVERED, Grid, check_services, editor_rows, picker_rows, service_image
from volume import Volume, append
from test_application import CHECKING, INSTALLED, REMOVED, probe_builds, verify_seals


def check_boot_stalls():
    # The diagnostic console is the independent observation channel.
    # Init also checks the exact cancellation outcome and requires a
    # launch, fault collection and provider restart *before* expiry.
    configure_q35()
    for role in ("display", "keyboard"):
        name = f"boot-stalled-{role}"
        image = BUILD / f"{name}.img"
        programs = {k: k for k in ("shell", "console", "grid", "grid-view", "fault", "echo", "display")}
        make_image(image, {**programs, "init": "probe-init", "filesystem": "lifecycle", role: "lifecycle"})
        with boot(name, image, GRID_DEVICES) as serial:
            serial.prompt()
            serial.command("echo still here", "still here\r\n")


def check_power_stalls():
    configure_q35(serial="none")
    for mode, phase in enumerate(("queued", "accepted"), 1):
        name = f"power-stalled-{phase}"
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            folder = Path(tmp)
            image = folder / "grid.img"
            apps = {**GRID_APPS, "filesystem": f"stall-{mode}", "shell": "gpu-recovery-shell"}
            devices = prepare_display(folder, image, apps)
            with monitor() as (flags, execute), boot(name, image, devices + flags) as vm:
                g = Grid(execute, name)
                g.submit("before", "write note saved", "saved revision 1 (durable)")
                g.type("shutdown\n")
                left = g.lines
                left[-1] += "shutdown"
                left += ["Checking jobs and flushing storage...", ""]
                right = [BANNER, PROMPT]
                g.key("ctrl", "ret")
                g.verify_pair("waiting", 1, left, right, timeout=3)
                g.type("test-grid-fault\n")
                right[-1] += "test-grid-fault"
                right += ["init: shell faulted", BANNER, PROMPT]
                g.verify_pair("restarted", None, left, right, lost=1, timeout=3)
                g.type("old\n")
                g.key("ctrl", "bracket_right")
                g.verify_pair("refocused", 1, left, right, timeout=3)
                g.type("echo live\n")
                right[-1] += "echo live"
                right += ["live", PROMPT]
                g.verify_pair("independent", 1, left, right, timeout=3)
                left[-1:] = ["Storage timed out. Check before retry.", PROMPT]
                g.verify_pair("timeout", 1, left, right, timeout=10)
                g.type("write other safe\n")
                right[-1] += "write other safe"
                right = (right + ["saved revision 1 (durable)", PROMPT])[-8:]
                g.verify_pair("released", 1, left, right)
                assert vm.process.poll() is None
            volume = Volume(folder / "volume-0.img")
            volume.verify()
            assert volume.read("home/note") == b"saved"
            assert volume.read("home/other") == b"safe"


def stopped_frame(title, detail="Press and release F12 to retry the desktop."):
    # Compare every pixel to catch a stale client painting over the notice.
    background = (14, 21, 32)
    frame = bytearray(bytes(background) * 1920 * 1080)
    font = Path("user/console/ascii.bin").read_bytes()
    colors = [bytes(b + (234 - b)*a//255 for b in background) for a in range(256)]
    for i, text in enumerate((title, detail,
                              "Resetting the VM can lose unsaved changes.")):
        x, y = (1920 - len(text)*13)//2, (1080-28)//2 + (i-1)*48
        for row in range(28):
            for j, char in enumerate(text):
                start = ((ord(char)-32)*28+row)*13
                at = ((y+row)*1920+x+j*13)*3
                frame[at:at+39] = b"".join(colors[a] for a in font[start:start+13])
    return [(0, frame)]


def check_restart_limit(key, title, *, witness=True, image=None, devices=GRID_DEVICES):
    if image is None:
        name = f"limit-{key}" if witness else f"limit-{key}-normal"
        image = BUILD / f"{name}.img"
        programs = {p: p for p in ("console", "display", "keyboard", "echo", "filesystem", "files", "grid-view")}
        make_image(image, {**programs, "shell": "desktop-shell" if witness else "shell",
                           "grid": "limit-grid", "init": "limit-init" if witness else "init"})
    else:
        name = image.stem
    with monitor() as (flags, execute), boot(name, image, devices + flags):
        g = Grid(execute, name)
        g.type("echo draft")
        left = [BANNER, PROMPT + "echo draft"]
        g.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        g.verify_pair("open", 1, left, right)
        if witness:
            g.type("test-grid-away\n")
            right[-1] += "test-grid-away"
            right += ["watching desktop", ""]
        else:
            g.type("echo normal")
            right[-1] += "echo normal"
        g.verify_pair("worker", 1, left, right)
        g.key("ctrl", "bracket_right")
        before = g.verify_pair("draft", 0, left, right)
        for i in range(3):
            g.key("ctrl", key)
            g.verify_pair(f"inactive-{i}", None, left, right)
            g.type("old\n")
            g.key("ctrl", "bracket_right")
            assert g.verify_pair(f"active-{i}", 0, left, right) == before
        # Test init publishes only after an independent shell has launched
        # and collected echo and its own successful exit was collected.
        # Hold F12 across the failure. Its eventual release belongs to
        # the old interval and cannot authorize rebuilding the desktop.
        g.edge(True, "f12")
        g.key("ctrl", key)
        expected = stopped_frame(title)
        g.verify_pixels("stopped", expected)
        g.edge(False, "f12")
        g.type("bad\n")
        g.key("ctrl", "bracket_right")
        g.verify_pixels("stable", expected)
        g.edge(True, "f12")
        time.sleep(0.55)
        g.verify_pixels("held", expected)
        g.edge(False, "f12")
        if witness:
            right[-1] = "while away"
            right += ["init: shell exited", BANNER, PROMPT]
            if key == "i":
                # The diagnostic build aborts scene construction on this
                # attempt after successfully replacing the input service.
                failed = stopped_frame("Compositor stopped")
                g.verify_pixels("aborted", failed)
                g.type("old\n")
                time.sleep(0.3)
                g.verify_pixels("no-loop", failed)
                g.key("f12")
        g.verify_pair("restored", None, left, right)
        g.type("bad\n")
        g.key("ctrl", "bracket_right")
        g.verify_pair("focus", 0, left, right)
        g.key("ret")
        left += ["draft", PROMPT]
        g.verify_pair("left", 0, left, right)
        if not witness:
            # Explicit recovery never replenishes the failed role's budget.
            g.key("ctrl", key)
            g.verify_pixels("still-exhausted", expected)
            g.key("f12")
            g.verify_pair("second-retry", None, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("selected", 0, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("right", 1, left, right)
            g.key("ret")
            right += ["normal", PROMPT]
            g.verify_pair("right-ran", 1, left, right)
            if key == "i":
                check_closed_retry(g, left, right)


def check_limits():
    configure_q35(serial="none")
    for key, title in (("i", "Keyboard service stopped"), ("ret", "Compositor stopped"),
                       ("t", "Desktop supervisor stopped")):
        check_restart_limit(key, title)
        check_restart_limit(key, title, witness=False)


def check_rebinding():
    configure_q35(serial="none")
    name = "grid-rebinding"
    image = BUILD / f"{name}.img"
    apps = {p: p for p in ("init", "console", "display", "keyboard", "echo", "filesystem", "files", "grid-view")}
    make_image(image, {**apps, "shell": "gpu-recovery-shell", "grid": "binding-grid"})
    with monitor() as (flags, execute), boot(name, image, GRID_DEVICES + flags):
        g = Grid(execute, name)
        g.type("echo left")
        left = [BANNER, PROMPT+"echo left"]
        g.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        g.verify_pair("open", 1, left, right)
        g.type("test-grid-stall draft\n")
        right[-1] += "test-grid-stall draft"
        right += ["reader paused", "drft"]
        before = g.verify_pair("paused", 1, left, right, caret=(3, 2))
        # Leave text, Enter and an active repeat in the old provider and
        # terminal. More events follow the fault in the same device batch.
        g.burst("old\n", held="b")
        time.sleep(0.12)
        g.burst("late\n", shortcut="i")
        g.verify_pair("rebound", None, left, right)
        g.type("no\n")
        g.key("ctrl", "bracket_right")
        assert g.verify_pair("selected", 1, left, right, caret=(3, 2)) == before
        time.sleep(0.6)
        g.edge(False, "b")
        g.key("a")
        right[-1] = "draft"
        right += [PROMPT]
        g.verify_pair("fresh", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("sibling", 0, left, right)
        g.key("ret")
        left += ["left", PROMPT]
        g.verify_pair("command", 0, left, right)


def check_generation_limit():
    configure_q35(serial="none")
    name = "grid-generation-limit"
    image = BUILD / f"{name}.img"
    apps = {p: p for p in ("init", "console", "display", "shell", "echo", "filesystem", "files", "grid-view", "grid")}
    make_image(image, {**apps, "keyboard": "generation-keyboard"})
    with monitor() as (flags, execute), boot(name, image, GRID_DEVICES + flags):
        g = Grid(execute, name)
        g.type("echo draft")
        g.lines[-1] += "echo draft"
        g.verify("draft")
        g.key("f12")  # Advance the next reset to the last positive identity.
        g.burst("old\n", shortcut="bracket_right")
        g.verify("last", focused=False)
        g.burst("stale\n", shortcut="bracket_right", held="a")
        expected = stopped_frame("Keyboard driver stopped", "Input is disabled for this boot.")
        g.verify_pixels("stopped", expected)
        time.sleep(0.6)
        g.edge(False, "a")
        g.key("ctrl", "bracket_right")
        g.key("f12")
        g.verify_pixels("retired", expected)


def check_rollback():
    name = "grid-rollback"
    image = BUILD / f"{name}.img"
    programs = {p: p for p in ("console", "display", "keyboard", "echo", "filesystem", "files", "grid-view")}
    make_image(image, {**programs, "shell": "gpu-recovery-shell", "grid": "memory-grid",
                       "init": "memory-init"}, kernel="memory-kernel.elf")
    check_services(name, image=image)


def check_wait_pressure():
    configure_q35(serial="none")
    name = "grid-wait-pressure"
    image = BUILD / f"{name}.img"
    apps = {p: p for p in ("init", "console", "display", "keyboard", "echo", "filesystem", "files", "grid-view", "grid")}
    make_image(image, {**apps, **dict.fromkeys(("shell", "park", "done", "holder"), "gpu-recovery-shell")})
    with monitor() as (flags, execute), boot(name, image, GRID_DEVICES + flags):
        g = Grid(execute, name)
        left, right = [BANNER, PROMPT], [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("opened", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("left", 0, left, right)

        def command(step, slot, cmd, *output):
            lines = right if slot else left
            g.type(cmd+"\n")
            lines[-1] += cmd
            lines[:] = (lines+[*output, PROMPT])[-8:]
            g.verify_pair(step, slot, left, right)

        for stage, message in (("hold", "workers held"), ("exits", "exits held")):
            command(stage, 0, "test-grid-"+stage, message)
            command(stage+"-refused", 0, "workspace .", "Cannot start. Wait for a program to exit.")
            g.key("ctrl", "bracket_right")
            g.verify_pair(stage+"-right", 1, left, right)
            g.type("test-grid-fault")
            right[-1] += "test-grid-fault"
            g.verify_pair(stage+"-before", 1, left, right)
            g.burst("\necho stale\n")
            right[:] = (right+["init: shell faulted", BANNER, PROMPT])[-8:]
            g.verify_pair(stage+"-restarted", None, left, right, lost=1)
            g.type("bad\n")
            g.key("ctrl", "bracket_right")
            g.verify_pair(stage+"-active", 1, left, right)
            command(stage+"-fresh", 1, "echo fresh", "fresh")
            g.key("ctrl", "bracket_right")
            g.verify_pair(stage+"-switch", 0, left, right)
            command(stage+"-free", 0, "test-grid-free", "waits reclaimed")
            command(stage+"-reuse", 0, "workspace .", BANNER)
            command(stage+"-back", 0, "exit")


def allow_reboot():
    # A reset must leave the process running. Only shutdown should exit.
    return patch.dict(os.environ, QEMU_FLAGS=os.environ["QEMU_FLAGS"].replace("-no-reboot", ""))


def check_installed_crash():
    configure_q35(serial="none")
    name = "grid-app-crash"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, allow_reboot():
        folder = Path(tmp)
        image = folder / "grid.img"
        devices = prepare_display(folder, image)
        package = probe_builds(folder, names=("one",))["one"]
        disk = folder / "volume-0.img"
        append(Volume(disk), "home/local", package)
        with monitor() as (flags, execute), boot(name, image, devices + flags) as vm:
            g = Grid(execute, name)
            g.submit("install", "install local", CHECKING, INSTALLED)
            g.submit("remove", "remove local")
            g.submit("save", "write note saved", "saved revision 1 (durable)")
            g.edit("edit", "edit note", "saved")
            g.type("my ")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("my saved", column=3)
            g.verify("draft")
            g.key("ctrl", "ret")
            g.verify_pair("opened", 1, left, right)
            for i in range(3):
                g.type("probe crash\n")
                right[-1] += "probe crash"
                right[:] = (right+["running one", "Command faulted. Check for changes.", PROMPT])[-8:]
                g.verify_pair(f"fault-{i}", 1, left, right)
            g.type("read note\n")
            right[-1] += "read note"
            right[:] = (right+["saved", PROMPT])[-8:]
            g.verify_pair("previous", 1, left, right)
            g.key("ctrl", "w")
            g.centered("closed", left, True)
            g.save("published", "saved revision 2 (durable)")
            g.submit("clean", "ps", "No running commands.")
            g.submit("again", 'probe "two words" "" last', "checked one")
            g.type("reboot\n")
            g.lines = [BANNER, PROMPT]
            g.verify("boot", timeout=25)
            g.submit("durable", "read note", "my saved")
            g.submit("installed", 'probe "two words" "" last', "checked one")
            g.submit("uninstall", "apps --remove probe", REMOVED)
            g.submit("verify", "read note", "my saved")
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0
        final = verify_seals(disk)
        assert not final.read_registrations() and final.read("home/note") == b"my saved"


def check_shell_retry():
    configure_q35(serial="none")
    name = "grid-shell-retry"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp)
        image = folder / "grid.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "shell": "gpu-recovery-shell"})
        with monitor() as (flags, execute), boot(name, image, devices + flags) as vm:
            g = Grid(execute, name)
            g.submit("saved", "write note saved", "saved revision 1 (durable)")
            g.edit("draft", "edit note", "saved")
            g.type("my ")
            g.lines[-6:] = editor_rows("my saved", column=3)
            g.verify("changed")
            g.key("ctrl", "c")
            g.lines = (g.lines+["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
            g.verify("pending")
            for i in range(3):
                g.handoff(f"restart-{i}", "test-grid-fault", "init: shell faulted",
                          BANNER, DRAFT_NOTICE, recovery=True)

            # Queue a Ctrl+R behind the fourth fault in the old interval.
            g.type("test-grid-fault")
            g.lines[-1] += "test-grid-fault"
            g.verify("armed-fault")
            reports = ["init: shell faulted", "init: automatic restarts stopped", ""]
            g.edge(True, "ret", "ctrl", "r")
            g.lines = (g.lines+reports)[-8:]
            g.verify("stopped", stopped=True)
            time.sleep(0.55)
            g.edge(False, "ret", "ctrl", "r")
            g.type("echo stale\n")
            g.verify("no-automatic-retry", stopped=True)

            left, right = g.lines, [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("two", 1, left, right, stopped={0})

            def other(step, command, *responses):
                g.type(command+"\n")
                right[-1] += command
                right[:] = (right+[*responses, PROMPT])[-8:]
                g.verify_pair(step, 1, left, right, stopped={0})

            other("denied", "edit", "No draft here. Use edit path.")
            other("drop", "edit discard draft", "No draft here. Use edit path.")
            other("alive", "read note", "saved")
            for command in ("reboot", "shutdown"):
                other(command, command, "Checking jobs and flushing storage...",
                      "Recover or discard the draft first.")
            assert vm.process.poll() is None
            g.key("ctrl", "w")
            g.lines = left
            g.verify("alone", stopped=True)
            g.key("ctrl", "w")
            g.key("ctrl", "ret")
            g.verify("reopened", focused=False, stopped=True)
            g.key("ctrl", "r")
            g.verify("ignored-unfocused", focused=False, stopped=True)
            g.key("ctrl", "bracket_right")
            g.verify("selected-again", stopped=True)

            # Each new fault must stop again. Hold the chord through startup
            # and require fresh focus before any typed text can be accepted.
            for i in range(2):
                g.edge(True, "ctrl", "r")
                g.lines = (g.lines[:-1]+[BANNER, DRAFT_NOTICE, PROMPT])[-8:]
                g.verify(f"restarted-{i}", focused=False, lost=True)
                g.edge(False, "ctrl", "r")
                g.type("bad\n")
                g.key("ctrl", "bracket_right")
                g.verify(f"ready-{i}")
                if i == 0:
                    g.type("test-grid-fault\n")
                    g.lines[-1] += "test-grid-fault"
                    g.lines = (g.lines+reports)[-8:]
                    g.verify("exhausted-again", stopped=True)
                    time.sleep(0.3)
                    g.verify("still-stopped", stopped=True)
            # Leave room for a slow Save As progress frame. Recovery
            # must also work after the old transcript is cleared.
            g.type("clear\n")
            g.lines = [PROMPT]
            g.verify("cleared")
            rows = editor_rows("my saved", column=3, status=RECOVERED)
            g.handoff("recover", "edit", *rows[:-1], reader=rows[-1])
            g.key("ctrl", "s")
            g.lines[-6:] = picker_rows("draft-copy")
            g.verify("detached")
            g.type("rescued\n")
            g.quit_copy("rescued", g.lines, "rescued", "my saved", 3)
            g.lines[-2:] = ["Save As > rescued", "saved revision 1 (durable)", PROMPT]
            g.verify("saved-copy")
            g.submit("original", "read note", "saved")
            g.submit("copy", "read rescued", "my saved")
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0
        v = Volume(folder / "volume-0.img")
        v.verify()
        assert v.read("home/note") == b"saved"
        assert v.read("home/rescued") == b"my saved"


def check_shell_retry_takeover():
    configure_q35(serial="none")
    name = "grid-shell-retry-takeover"
    image = BUILD / f"{name}.img"
    apps = {p: p for p in ("init", "console", "display", "keyboard", "echo", "filesystem", "files", "grid-view")}
    make_image(image, {**apps, "init": "recovery-init", "grid": "desktop-grid",
                       "shell": "gpu-recovery-shell", "park": "gpu-recovery-shell"})
    with monitor() as (flags, execute), boot(name, image, GRID_DEVICES + flags):
        g = Grid(execute, name)
        g.submit("pressure", "test-grid-full", "slots full")
        g.type("echo held")
        g.lines[-1] += "echo held"
        left, right = g.lines, [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("two", 1, left, right)
        for i in range(4):
            g.type("test-grid-fault\n")
            right[-1] += "test-grid-fault"
            right.append("init: shell faulted")
            if i < 3:
                right = (right+[BANNER, PROMPT])[-8:]
                g.verify_pair(f"restart-{i}", None, left, right, lost=1)
                g.key("ctrl", "bracket_right")
                g.verify_pair(f"ready-{i}", 1, left, right)
        right = (right+["init: automatic restarts stopped", ""])[-8:]
        g.verify_pair("stopped", 1, left, right, stopped={1})
        # The diagnostic desktop faults on a third open. Its successor
        # must rediscover a previously observed offer without starting it.
        g.key("ctrl", "ret")
        g.verify_pair("takeover", None, left, right, stopped={1})
        g.key("ctrl", "bracket_right")
        g.verify_pair("sibling", 0, left, right, stopped={1})
        g.key("ctrl", "bracket_right")
        g.verify_pair("owner", 1, left, right, stopped={1})
        # Recovery init aborts this construction after granting output.
        # Keep the keys down through failure, then require a new selection.
        g.edge(True, "ctrl", "r")
        right = (right[:-1]+["init: shell start failed", "init: automatic restarts stopped", ""])[-8:]
        g.verify_pair("aborted", None, left, right, stopped={1})
        time.sleep(0.55)
        g.edge(False, "ctrl", "r")
        g.verify_pair("one-attempt", None, left, right, stopped={1})
        g.key("ctrl", "bracket_right")
        g.verify_pair("new-gesture", 1, left, right, stopped={1})
        g.key("ctrl", "r")
        right = (right[:-1]+[BANNER, PROMPT])[-8:]
        g.verify_pair("restarted", None, left, right, lost=1)
        g.key("ctrl", "bracket_right")
        g.verify_pair("active", 1, left, right)
        g.type("echo back\n")
        right[-1] += "echo back"
        right = (right+["back", PROMPT])[-8:]
        g.verify_pair("healthy", 1, left, right)


def check_both_shells_stopped():
    configure_q35(serial="none")
    name = "grid-both-shells-stopped"
    image = service_image(name, "gpu-recovery-shell")
    with monitor() as (flags, execute), boot(name, image, GRID_DEVICES+flags):
        g = Grid(execute, name)
        lines = [[BANNER, PROMPT], [BANNER, PROMPT]]
        stopped = set()

        def check(step, active, lost=None):
            g.verify_pair(step, active, *lines, stopped=stopped, lost=lost)

        g.key("ctrl", "ret")
        check("opened", 1)
        for slot in (1, 0):
            stream = lines[slot]
            for i in range(4):
                g.type("test-grid-fault\n")
                stream[-1] += "test-grid-fault"
                stream.append("init: shell faulted")
                if i == 3:
                    stream[:] = (stream+["init: automatic restarts stopped", ""])[-8:]
                    stopped.add(slot)
                    check(f"stopped-{slot}", slot)
                else:
                    stream[:] = (stream+[BANNER, PROMPT])[-8:]
                    check(f"restart-{slot}-{i}", None, slot)
                    g.key("ctrl", "bracket_right")
                    check(f"ready-{slot}-{i}", slot)
            if slot == 1:
                g.key("ctrl", "bracket_right")
                check("switch", 0)

        # Input replacement while no reader exists must neither consume
        # an offer nor dismiss reactivation for the next shell prompt.
        g.key("ctrl", "i")
        check("lost-input", None)
        for slot in (0, 1):
            stream = lines[slot]
            g.key("ctrl", "bracket_right")
            check(f"selected-{slot}", slot)
            g.key("ctrl", "r")
            stopped.remove(slot)
            stream[:] = (stream[:-1]+[BANNER, PROMPT])[-8:]
            check(f"recovered-{slot}", None, slot)
            g.key("ctrl", "bracket_right")
            check(f"usable-{slot}", slot)
            g.type("echo ok\n")
            stream[-1] += "echo ok"
            stream[:] = (stream+["ok", PROMPT])[-8:]
            check(f"echo-{slot}", slot)


def exhaust_provider(g, *, temporary):
    root = "@temporary" if temporary else "@home"
    trigger = "fault" if temporary else "diskfault"
    for attempt in range(4):
        if temporary:
            g.submit(f"write-{attempt}", "write @temporary/note test", "saved revision 1 (volatile)")
        prefix = "read "+root+"/"
        g.type(prefix)
        g.key("shift", "3")
        g.type(trigger+"\n")
        g.lines[-1] += prefix+"#"+trigger
        g.lines = (g.lines+["Directory or provider unavailable.",
                           "Use collections, then cd @name.", PROMPT])[-8:]
        g.verify(f"lost-{attempt}")
        if attempt < 3:
            expected = ["not found", "Check names with ls or collections."] if temporary else ["safe"]
            g.submit(f"fresh-{attempt}", "read "+root+"/note", *expected)
    g.submit("retired", "read "+root+"/note", "Provider restart limit reached.",
             "Use storage to find another volume.")


def check_provider_limit():
    configure_q35(serial="none")
    name = "grid-provider-limit"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, allow_reboot():
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        apps = {**GRID_APPS, "filesystem": "test-filesystem"}
        devices = prepare_display(folder, image, apps)
        with monitor() as (flags, execute), boot(name, image, devices + flags) as vm:
            g = Grid(execute, name)
            g.submit("before", "write note safe", "saved revision 1 (durable)")
            exhaust_provider(g, temporary=True)
            g.submit("collections", "collections", "@home", "@documents", "@projects",
                     "@downloads", "@archive", "@temporary restart limit reached")
            g.submit("read", "read note", "safe")
            g.submit("after", "write after okay", "saved revision 1 (durable)")
            # Retiring the RAM provider never authorizes dropping a draft.
            g.edit("editor", "edit note", "safe")
            g.type("my ")
            g.lines[-6:] = editor_rows("my safe", column=3)
            g.verify("dirty")
            g.key("ctrl", "c")
            g.lines = (g.lines+["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
            g.verify("stopped")
            g.submit("blocked", "reboot", "Checking jobs and flushing storage...",
                     "Recover or discard the draft first.")
            g.submit("discard", "edit discard draft", "Draft discarded.")
            g.type("reboot\n")
            g.lines = [BANNER, PROMPT]
            g.verify("boot", timeout=25)
            g.submit("intact", "read after", "okay")
            g.submit("available", "write @temporary/note test", "saved revision 1 (volatile)")
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0

        # Fail the first physical flush after losing temporary storage.
        # Check the warning and retain access to the disk before retrying.
        name = "grid-provider-limit-flush"
        devices = prepare_display(folder, image, {**apps, "block": "power-test-block"})
        with monitor() as (flags, execute), boot(name, image, devices + flags) as vm:
            g = Grid(execute, name)
            exhaust_provider(g, temporary=True)
            g.submit("refused", "shutdown", "@temporary unavailable. Checking storage.",
                     "Flush failed. Check storage and retry.")
            g.submit("continue", "write retry saved", "saved revision 1 (durable)")
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0

        # The very same exit sequence on the disk must block both commands.
        name = "grid-provider-limit-disk"
        devices = prepare_display(folder, image, apps)
        with monitor() as (flags, execute), boot(name, image, devices + flags) as vm:
            g = Grid(execute, name)
            exhaust_provider(g, temporary=False)
            for cmd in ("shutdown", "reboot"):
                g.submit(cmd, cmd, "Checking jobs and flushing storage...", "Storage restart limit. System still on.")
                assert vm.process.poll() is None
            g.submit("live", "write @temporary/test yes", "saved revision 1 (volatile)")
        v = Volume(disk)
        v.verify()
        assert v.read("home/note") == b"safe" and v.read("home/after") == b"okay"
        assert v.read("home/retry") == b"saved"


def check_desktop_rescue():
    configure_q35(serial="none")
    name = "grid-desktop-rescue"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp)
        image = folder / "grid.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "grid": "limit-grid"})
        with monitor() as (flags, execute), boot(name, image, devices+flags) as vm:
            g = Grid(execute, name)
            g.submit("original", "write note saved", "saved revision 1 (durable)")
            g.type("clear\n")
            g.lines = [PROMPT]
            g.verify("clean")
            g.edit("editing", "edit note", "saved")
            g.type("my ")
            g.lines[-6:] = editor_rows("my saved", column=3)
            g.verify("dirty")
            left, right = g.lines, [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("pair", 1, left, right)
            g.type("edit copy\n")
            right[-1] += "edit copy"
            right.extend(editor_rows(""))
            g.verify_pair("other-editor", 1, left, right)
            g.type("private")
            right[-6:] = editor_rows("private", column=7)
            g.verify_pair("other-dirty", 1, left, right)
            g.key("ctrl", "c")
            right = (right+["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
            g.verify_pair("retained", 1, left, right)
            g.key("ctrl", "bracket_right")
            before = g.verify_pair("live", 0, left, right)
            for i in range(3):
                g.key("ctrl", "i")
                g.verify_pair(f"inactive-{i}", None, left, right)
                g.key("ctrl", "bracket_right")
                g.verify_pair(f"active-{i}", 0, left, right)
            g.burst("old\n", shortcut="i")
            warning = stopped_frame("Keyboard service stopped")
            g.verify_pixels("stopped", warning)
            g.key("ctrl", "r")
            g.verify_pixels("no-shortcut", warning)
            g.burst("old\n")  # Text cannot authorize a retry.
            g.key("f12")
            g.verify_pair("rebuilt", None, left, right)
            g.type("bad\n")
            g.key("ctrl", "bracket_right")
            assert g.verify_pair("same-frame", 0, left, right) == before
            g.save_and_quit()
            left[-6:] = ["saved revision 2 (durable)", PROMPT]
            g.verify_pair("saved", 0, left, right)
            g.type("shutdown\n")
            left[-1] += "shutdown"
            left.extend(["Checking jobs and flushing storage...", "Recover or discard the draft first.", PROMPT])
            g.verify_pair("guard", 0, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("other", 1, left, right)
            g.type("clear\n")
            right = [PROMPT]
            g.verify_pair("clear", 1, left, right)
            g.type("edit\n")
            right[-1] += "edit"
            right.extend(editor_rows("private", column=7, status=RECOVERED))
            g.verify_pair("recovered", 1, left, right)
            g.key("ctrl", "s")
            right[-6:] = picker_rows("draft-copy")
            g.verify_pair("destination", 1, left, right)
            g.type("rescued\n")
            g.quit_copy("rescued", right, "rescued", "private", 7, pane=1)
            right[-2:] = ["Save As > rescued", "saved revision 1 (durable)", PROMPT]
            g.verify_pair("copy", 1, left, right)
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0
        v = Volume(folder / "volume-0.img")
        v.verify()
        assert v.read("home/note") == b"my saved"
        assert v.read("home/rescued") == b"private"


def check_closed_retry(g, left, right):
    g.type("echo hidden")
    right[-1] += "echo hidden"
    g.verify_pair("draft-before-close", 1, left, right)
    g.key("ctrl", "w")
    g.centered("closed", left, True)
    g.key("ctrl", "i")
    g.verify_pixels("third-stop", stopped_frame("Keyboard service stopped"))
    g.key("f12")
    g.centered("still-closed", left, False)
    # The other two roles were deliberately withdrawn three times.
    # Their next real fault must still qualify for automatic replacement.
    g.key("ctrl", "bracket_right")
    g.centered("refocus-left", left, True)
    g.key("ctrl", "t")
    g.centered("automatic-desktop", left, False)
    g.key("ctrl", "ret")
    g.verify_pair("reopened", None, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("active-right", 1, left, right)
    g.key("ctrl", "ret")
    g.verify_pair("automatic-scene", None, left, right)


def check_session_loss():
    configure_q35(serial="none")
    name = "grid-session-loss"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp)
        image = folder / "grid.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "grid": "session-grid"})
        with monitor() as (flags, execute), boot(name, image, devices+flags) as vm:
            g = Grid(execute, name)
            left, right = [BANNER, PROMPT], [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("opened", 1, left, right)
            g.type("echo kept")
            right[-1] += "echo kept"
            g.key("ctrl", "bracket_right")
            g.verify_pair("draft", 0, left, right)
            g.type("clear\n")
            panel = recovery_panel(270, session=1)
            def lost(step, active):
                g.verify_pixels(step, panel + terminal_grid(right, active, area=(990, 368, 660, 344)))
            lost("isolated", False)
            g.type("blind\n")
            g.key("ctrl", "2")
            g.key("ctrl", "bracket_right")
            lost("healthy", True)
            g.key("ret")
            right += ["kept", PROMPT]
            lost("ran", True)
            g.burst("bad\n", shortcut="1")
            g.verify_pair("fresh", None, left, right)
            g.type("blind\n")
            g.key("ctrl", "bracket_right")
            g.verify_pair("refocus", 0, left, right)
            g.type("echo ok\n")
            left = [BANNER, PROMPT+"echo ok", "ok", PROMPT]
            g.verify_pair("works", 0, left, right)
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0


def check_session_jobs():
    configure_q35(serial="none")
    name = "grid-session-jobs"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp)
        image = folder / "grid.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "grid": "session-grid"})
        with monitor() as (flags, execute), boot(name, image, devices+flags) as vm:
            g = Grid(execute, name)
            g.submit("write", "write note old", "saved revision 1 (durable)")
            g.edit("editing", "edit note", "old")
            g.type("kept ")
            left = g.lines
            left[-6:] = editor_rows("kept old", column=5)
            g.verify("dirty")
            g.key("ctrl", "ret")
            right = [BANNER, PROMPT]
            g.verify_pair("open", 1, left, right)
            g.type("edit note\n")
            right[-1] += "edit note"
            right.extend(editor_rows("old"))
            g.verify_pair("two-editors", 1, left, right)
            g.type("lost ")
            right[-6:] = editor_rows("lost old", column=5)
            g.verify_pair("both-dirty", 1, left, right)
            # This fixture faults the session itself on an armed cancel.
            g.key("ctrl", "c")
            panel = recovery_panel(990, session=2)
            def survivor(step, focused):
                grid = terminal_grid(left, focused, caret=editor_caret(left), area=(270, 368, 660, 344))
                g.verify_pixels(step, panel + grid)
            survivor("lost", False)
            for key in ("i", "t"):
                g.key("ctrl", "bracket_right")
                survivor("before-"+key, True)
                g.key("ctrl", key)
                survivor("after-"+key, False)
            g.key("ctrl", "bracket_right")
            survivor("focused", True)
            g.save_and_quit()
            left[-6:] = ["saved revision 2 (durable)", PROMPT]
            survivor("saved", True)
            g.type("ps\n")
            left[-1] += "ps"
            left = (left+["No running commands.", PROMPT])[-8:]
            survivor("collected", True)
            g.type("clear\n")
            g.verify_pixels("both-lost", recovery_panel(270, session=1)+panel)
            g.key("ctrl", "2")
            right = [BANNER, PROMPT]
            g.verify_pixels("right-only", recovery_panel(270, session=1)+
                            terminal_grid(right, False, area=(990, 368, 660, 344)))
            # Input queued with the shortcut belongs to the inactive generation.
            # Wait for the selected prompt before sending the real command.
            g.burst("old\n", shortcut="bracket_right")
            g.verify_pixels("right-focused", recovery_panel(270, session=1)+
                            terminal_grid(right, True, area=(990, 368, 660, 344)))
            g.type("read note\n")
            right[-1] += "read note"
            right.extend(["kept old", PROMPT])
            g.verify_pixels("read", recovery_panel(270, session=1)+
                            terminal_grid(right, True, area=(990, 368, 660, 344)))
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0
        disk = Volume(folder / "volume-0.img")
        disk.verify()
        assert disk.read("home/note") == b"kept old"


if __name__ == "__main__":
    check_boot_stalls()
    check_power_stalls()
    check_rollback()
    check_limits()
    check_rebinding()
    check_generation_limit()
    check_wait_pressure()
    check_installed_crash()
    check_provider_limit()
    check_shell_retry()
    check_shell_retry_takeover()
    check_both_shells_stopped()
    check_desktop_rescue()
    check_session_loss()
    check_session_jobs()
