"""Check incremental Make decisions without invoking a compiler or using the real build tree."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
PAIRED = "build/mvp-paired/"
GUESTS = [PAIRED + f for f in ("loader.obj", "kernel.o", "init.elf", "grid.elf", "keyboard32.elf")]
GUESTS += ["build/test-init.elf", "build/trace-kernel.elf", "build/turn-exercise.elf"]
HOST = "build/appcheck"


class BuildTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for name in ("Makefile", "arch", "kernel", "loader", "shared", "tools", "user"):
            (self.root / name).symlink_to(ROOT / name)
        # Stand in for a completed build. Only the inputs named with -W are newer.
        (self.root / PAIRED).mkdir(parents=True)
        for path in ["build/syscall.o", "build/memcpy.o", "build/cpu.o", *GUESTS, HOST]:
            (self.root / path).touch()

    def plan(self, targets, newer=()):
        env = {key: os.environ[key] for key in ("PATH", "HOME") if key in os.environ}
        flags = [f"-W{path}" for path in newer]
        return subprocess.check_output(["make", "-sn", "MVP_BUILD=paired", *flags, *targets],
                                       cwd=self.root, env=env, text=True)

    def test_host_only_edits_leave_guest_and_diagnostic_builds_current(self):
        tests = []
        for package in ("kernel", "loader", "shared", "user"):
            for path in (ROOT / package).rglob("*_test.odin"):
                # The suffix is a Make convention. Odin still needs an explicit guard.
                self.assertIn(path.read_text().splitlines()[0], ("#+build !freestanding", "#+build linux"), path)
                tests.append(path.relative_to(ROOT))
        self.assertTrue(tests)
        self.assertEqual(self.plan(GUESTS, tests), "")

    def test_production_inputs_still_rebuild_their_consumers(self):
        for source, target, package in (
            ("loader/graphics.odin", "loader.obj", "loader"),
            ("kernel/memory.odin", "kernel.o", "kernel"),
            ("user/init/main.odin", "init.elf", "user/init"),
            ("user/keyboard/main.odin", "keyboard32.elf", "user/keyboard"),
            ("shared/heap/heap.odin", "init.elf", "user/init"),
            ("shared/selection/handoff.odin", "grid.elf", "user/compositor"),
            ("shared/render/client_surface.odin", "grid.elf", "user/compositor"),
            ("shared/terminal/display.odin", "grid.elf", "user/compositor"),
        ):
            with self.subTest(source=source):
                self.assertIn(f"odin build {package} ", self.plan([PAIRED + target], [source]))
        self.assertIn("odin build user/init ", self.plan(["build/test-init.elf"], ["user/init/main.odin"]))
        self.assertIn("odin build user/exercise ", self.plan(["build/turn-exercise.elf"], ["user/exercise/main.odin"]))

    def test_host_checker_keeps_its_own_imports(self):
        self.assertEqual(self.plan([HOST]), "")
        for path in ("shared/image/image_test.odin", "shared/native/window.odin", "shared/heap/heap.odin"):
            with self.subTest(path=path):
                self.assertIn("odin build tools/appcheck ", self.plan([HOST], [path]))


if __name__ == "__main__":
    unittest.main()
