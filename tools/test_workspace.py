"""Start the extracted kit with its own launcher and lose, copy, replace and restore its disk."""
from contextlib import contextmanager
from hashlib import sha256
import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import zipfile

from fixture_io import copy_entry, write_image
from bundle import BUILD
from desk import Desk
import pairing
from mvp import ARCHIVE
from regression_timeline import phase as report_phase
from test_display import monitor, verify_accel
from test_grid import BANNER, PROMPT, Grid
from test_mvp import extract_kit
from volume import Volume

NOTE = "@projects/note"
REVISION = dict(first=1, second=2, third=3, fourth=4, fifth=5, sixth=6)
OFFLINE = ("provider unavailable", "Check available volumes with storage.")


class Session:
    def __init__(self, g, launcher, pids, log):
        self.g, self.launcher, self.pids, self.log = g, launcher, pids, log

    @property
    def vm(self):
        """The latest VM. A launcher can start another one after a reboot."""
        return self.started()[-1]

    def started(self):
        return [int(line) for line in self.pids.read_text().split()] if self.pids.exists() else []

    def finish(self, *, lost=False, at=0):
        """Shut down. With lost, a disk is missing and @temporary holds something, so Zosimos asks first in terminal at."""
        if lost:
            Desk(self.g, at).asks("shutdown")
        self.g.type("yes\n" if lost else "shutdown\n")
        assert self.launcher.wait(timeout=20) == 0, self.log.read_text()


def command(folder, accel="tcg", window=False):
    # The headless fixture can suppress QEMU's own widget. Real presenter
    # checks exercise the ordinary defaults on a windowed desktop.
    how = ["--frontend", "qemu-gtk"] if not window or window == "qemu-gtk" else []
    return [sys.executable, folder/"run.py", "--accel", accel, *how]


@contextmanager
def start(folder, name, *, suite="workspace", extra=(), relay=(), window=False, accel="tcg", env=(), launcher=None, swap=None):
    """Run the shipped launcher unchanged, or the given source one. Only its QEMU command gets a test monitor and, without window, no display.
    swap is a piece of its arguments and what to put there instead. relay is a program that starts QEMU itself and writes the VM's id. A window needs env to name a private display."""
    report_phase(f"{suite} {name}")
    base = folder.parent
    with monitor() as (qmp, execute):
        wrapper, pids, log = base/"qemu", base/"pids", base/f"{name}.log"
        wrapper.write_text("#!/usr/bin/env bash\n"
                           + ("" if relay else f"echo $$ >> {shlex.quote(str(pids))}\n") +
                           'args=("$@")\n'
                           + ("" if window else 'for i in "${!args[@]}"; do case ${args[i]} in gtk,*) args[i]=none;; esac; done\n') +
                           (f'args=("${{args[@]/{swap[0]}/{swap[1]}}}")\n' if swap else "") +
                           f'exec {shlex.join([*map(str, relay), os.environ["QEMU"]])} "${{args[@]}}" {shlex.join([*qmp, *map(str, extra)])}\n')
        wrapper.chmod(0o700)
        pids.unlink(missing_ok=True)
        # Never the person's own display. The launcher shows its notices there as dialogs.
        hidden = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY")}
        with log.open("w") as out, subprocess.Popen(launcher or command(folder, accel, window), env=hidden | dict(QEMU=str(wrapper)) | dict(env),
                                                    stdout=out, stderr=out, stdin=subprocess.DEVNULL) as launcher:
            s = Session(None, launcher, pids, log)
            try:
                s.g = Grid(execute, f"{suite}-{name}")
                verify_accel(execute, accel)
                yield s
            except BaseException:
                print(f"The launcher said:\n{log.read_text()}", file=sys.stderr, flush=True)
                raise
            finally:
                # All are this test's own processes. The VM may outlive its launcher.
                if launcher.poll() is None:
                    launcher.kill()
                    launcher.wait()
                for vm in s.started():
                    if alive(vm):
                        os.kill(vm, signal.SIGKILL)
                        gone(vm)
    print("PASS", suite, name, flush=True)


def alive(pid):
    try:
        return Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] != "Z"
    except (FileNotFoundError, ProcessLookupError):  # The second if it ended after the file was opened.
        return False


def gone(pid):
    until = time.monotonic()+10
    while alive(pid):
        assert time.monotonic() < until
        time.sleep(.02)


def snapshot(folder):
    return [sha256((folder/n).read_bytes()).hexdigest() for n in ("volume-0.img", pairing.RECORD, "mounts.json", "boot.img")]


def offline(folder, name, reason, *, closed=False):
    """The desktop starts and temporary work continues. Nothing reaches the disk or the record."""
    before = snapshot(folder)
    with start(folder, name) as s:
        text = s.log.read_text()
        assert reason in text and "(CF)" in text, text
        s.g.submit("read", f"read {NOTE}", *OFFLINE)
        s.g.submit("write", f"write {NOTE} risky", *OFFLINE)
        s.g.submit("app", "greet", "App storage unavailable. Check storage.")
        s.g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
        s.g.submit("again", "read @temporary/note", "safe")
        # Neither a shutdown inside Zosimos nor a closed VM may turn this start into a pairing.
        if closed:
            s.g.execute("quit")
            assert s.launcher.wait(timeout=10) == 0
        else:
            s.finish(lost=True)
    assert snapshot(folder) == before


def killed(folder):
    """Lose the launcher beside a running application. A save that starts later still completes. Then lose the VM."""
    with start(folder, "killed") as s:
        g = s.g
        assert "offline" not in s.log.read_text()
        g.submit("first", f"read {NOTE}", "first")
        left, right = g.lines, [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("two", 1, left, right)
        g.type("greet --wait\n")
        right[-1] += "greet --wait"
        right[:] = right+["Waiting. Press Ctrl+C to stop.", ""]
        g.verify_pair("waiting", 1, left, right)
        s.launcher.kill()
        assert s.launcher.wait(timeout=5) == -signal.SIGKILL and alive(s.vm)
        # The VM still owns the folder, so nothing else may open its disk.
        other = subprocess.run(command(folder), capture_output=True, text=True, timeout=20)
        assert other.returncode and "already in use" in other.stderr, other
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        line = f"write {NOTE} second"
        g.type(line+"\n")
        left[-1] += line
        left[:] = (left+["saved revision 2 (durable)", PROMPT])[-8:]
        g.verify_pair("saved", 0, left, right)
        os.kill(s.vm, signal.SIGKILL)
        gone(s.vm)
    record = json.loads((folder/pairing.RECORD).read_text())["images"]["volume-0.img"]
    assert record["state"] == "in use", record


def written(s):
    """Writes the VM has finished on the data disk since it started."""
    data, = [b for b in s.g.execute("query-blockstats") if b["device"] == "data0"]
    return data["stats"]["wr_operations"]


def interrupted(folder, name, old, new, cut):
    """Lose the launcher while a save is between its first and last write. With cut, lose the VM there as well."""
    with start(folder, name) as s:
        assert "offline" not in s.log.read_text()
        s.g.submit("full", f"write {NOTE} {old}", f"saved revision {REVISION[old]} (durable)")
        writes = written(s)  # What one whole save takes.
        # Four writes a second. Each stays far below the guest's own deadline.
        s.g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0, iops=0, iops_rd=0, iops_wr=4)
        s.g.type(f"write {NOTE} {new}\n")
        until = time.monotonic()+10
        point = writes//2 if cut else 1
        while written(s) < writes+point:
            assert time.monotonic() < until, "the save did not get that far"
            time.sleep(.02)
        s.launcher.kill()
        assert s.launcher.wait(timeout=5) == -signal.SIGKILL and alive(s.vm)
        at = written(s)-writes
        assert 0 < at < writes, "the launcher did not die during the save"
        if cut:
            os.kill(s.vm, signal.SIGKILL)
            gone(s.vm)
        else:
            s.g.lines[-1] += f"write {NOTE} {new}"
            s.g.lines = (s.g.lines+[f"saved revision {REVISION[new]} (durable)", PROMPT])[-8:]
            s.g.verify("saved", timeout=30)
            assert written(s) == 2*writes
            os.kill(s.vm, signal.SIGKILL)
            gone(s.vm)
        print(f"Launcher lost after {at} of {writes} writes", flush=True)
    record = json.loads((folder/pairing.RECORD).read_text())["images"]["volume-0.img"]
    assert record["state"] == "in use", record
    volume = Volume(folder/"volume-0.img")
    volume.verify()
    text = volume.read("projects/note").decode()
    assert text in ((old, new) if cut else (new,)), text
    return text


def main():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        base = Path(tmp).resolve()
        folder = base/"kit"
        folder.mkdir()
        with zipfile.ZipFile(ARCHIVE) as kit:
            extract_kit(kit, folder)
        disk = folder/"volume-0.img"
        with start(folder, "first") as s:
            s.g.submit("install", "install @downloads/greet.pkg", "Checking package... Ctrl+C to stop.",
                       "Installed. Use apps to check the build.")
            s.g.submit("write", f"write {NOTE} first", "saved revision 1 (durable)")
            s.finish()
            assert "offline" not in s.log.read_text()
        older = disk.read_bytes()
        folder = folder.rename(base/"renamed")
        disk = folder/"volume-0.img"
        killed(folder)
        offline(folder, "after-kill", "did not close normally")
        tool = subprocess.run([sys.executable, "tools/storage.py", "--folder", folder, "import", __file__, "@home/x"],
                              capture_output=True, text=True, timeout=60)
        assert tool.returncode and "did not close normally" in tool.stderr, tool
        # Stand in for a person who deliberately confirms this disk.
        pairing.pair(folder, json.loads((folder/"mounts.json").read_text()))
        with start(folder, "confirmed") as s:
            s.g.submit("second", f"read {NOTE}", "second")
            s.g.submit("app", "greet", "Hello from a local application!")
            s.finish()
        state = json.loads((folder/"mounts.json").read_text())
        assert interrupted(folder, "mid-save", "third", "fourth", False) == "fourth"
        offline(folder, "after-mid-save", "did not close normally")
        pairing.pair(folder, state)
        kept = interrupted(folder, "mid-save-cut", "fifth", "sixth", True)
        offline(folder, "after-cut", "did not close normally")
        pairing.pair(folder, state)
        with start(folder, "cut-confirmed") as s:
            s.g.submit("kept", f"read {NOTE}", kept)
            s.g.submit("app", "greet", "Hello from a local application!")
            s.g.submit("next", f"write {NOTE} second", f"saved revision {REVISION[kept]+1} (durable)")
            s.finish()
        copy = base/"copy"
        shutil.copytree(folder, copy, copy_function=copy_entry)
        offline(copy, "copy", "different file")
        original = folder/"aside.img"
        disk.rename(original)
        copy_entry(original, disk)
        offline(folder, "replaced", "different file", closed=True)
        original.rename(disk)
        with start(folder, "returned") as s:
            s.g.submit("second", f"read {NOTE}", "second")
            s.finish()
        current = disk.read_bytes()
        write_image(disk, older)
        offline(folder, "restored", "changed after")
        volume = Volume(disk)
        volume.verify()
        assert volume.read("projects/note") == b"first" and current != older
        # Restoring an older copy on purpose stays possible once a person confirms it.
        pairing.pair(folder, json.loads((folder/"mounts.json").read_text()))
        with start(folder, "restore-confirmed") as s:
            s.g.submit("first", f"read {NOTE}", "first")
            s.finish()


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the workspace test with Python assertions enabled")
    main()
