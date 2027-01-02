"""Host-only paired recovery tests. Run from the source root with Python 3."""
from pathlib import Path
import re
import subprocess
import tempfile

from test_input_dispatch import COMPOSITOR, declaration


def recovery_step():
    # Like test_input_interrupt.notice_step, run just the production dispatch
    # guards between scripted completions. No polling loop or device access.
    source = declaration("device_input.odin", "live_input")
    first = source.index("\t\t\tif signal == 0 && spare > 0")
    end = source.index("\t\t\twatch: [", first)
    offer = source.index("\t\t\tif offer > 0 && rt.is_ready", end)
    done = source.index("\t\t\tif expiry := point_due", offer)
    return ("""step :: proc(x: ^Journey) {
    g := &x.f.group
    keys, pointer, spare := x.keys, x.pointer, x.spare
    rt.state.now = x.f.clock
    check_key_interval(&points.recovery,g.targets[g.selected].generation)
    signal := 0
""" + source[first:end] + """
    ev := rt.Events{rt.state.available}
    offer := spare if points.recovery.cue.state != .Spare else 0
""" + source[offer:done] + """
    x.keys, x.pointer, x.spare = keys, pointer, spare
}
""")


def stage(root):
    for path in COMPOSITOR.glob("*.odin"):
        (root/path.name).symlink_to(path)
    (root/"transport").mkdir()
    (root/"transport/mock.odin").symlink_to(Path("tests/fixtures/transport/reverse_transport.odin").resolve())
    fixture = Path("tests/fixtures/compositor/reverse_recovery.odin").read_text()
    names = re.findall(r"^@\(test\)\n(\w+) ::", fixture, re.M)
    if len(names) != 4 or len(set(names)) != len(names):
        raise ValueError("Expected four distinct reverse recovery tests")
    parts = [fixture, recovery_step()]
    for name in ("Device_Input", "forget_read", "revoke_points", "lose_points", "submit_input",
                 "collect_input", "start_points", "claim_point", "point_turn", "key_turn"):
        parts.append(declaration("device_input.odin", name))
    for name in ("retry_edge", "await_retry"):
        parts.append(declaration("../keyboard/main.odin", name))
    (root/"reverse_test.odin").write_text("\n".join(parts))
    return names


def main():
    with tempfile.TemporaryDirectory(prefix="keyboard-first-") as folder:
        root = Path(folder)
        names = stage(root)
        print("Keyboard-first host tests:", ", ".join(names), flush=True)
        subprocess.run(["odin", "test", str(root), "-collection:os=shared", "-collection:user=user",
                        f"-define:REVERSE_DIR={root}", "-thread-count:1", "-define:GPU_GRID=true", "-define:OFFLINE_KIT=true",
                        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_RANDOM_SEED=7",
                        "-define:ODIN_TEST_NAMES="+",".join(names), f"-out:{root/'reverse'}"], check=True)
        # A filter matching no tests can otherwise look successful.
        for name in names:
            if not (root/name).is_file():
                raise RuntimeError(f"Test did not finish: {name}")


if __name__ == "__main__":
    main()
