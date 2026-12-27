"""Synthetic combined capture tests. No fixture commands or guest imports."""
import unittest

import standby_capture
import standby_order_report
import test_standby_order_report as fixtures


STANDBY = fixtures.RECIPE + fixtures.StandbyOrderTests.log
ZIP = "build/zosimos-mvp.zip"
INIT = "build/mvp-paired/init.elf"
COORD = "build/mvp-paired/hwcoord.elf"
HASHES = {ZIP: "f"*64, INIT: "1"*64, COORD: "2"*64}
PACKAGE = [f"Kit {HASHES[ZIP]}"]
for i, pair in enumerate((
        "run.py tools/mvp_vm.py", "README.md docs/guides/getting-started.md",
        "interactive.py tools/interactive.py", "pairing.py tools/pairing.py",
        "provision.py tools/provision.py", "release.py tools/release.py",
        "presenter-gtk build/presenter-gtk", "presenter-interactive build/presenter-interactive"), 3):
    HASHES[pair.split()[1]] = f"{i:064x}"
    PACKAGE.append(f"Identical {pair} {i:064x}")
PACKAGE.extend(["boot.img "+"b"*64, "volume-0.img "+"3"*64, "mounts.json "+"4"*64,
                "PASS complete package contents"])
FOOTER = [f"{HASHES[name]}  {name}" for name in (ZIP, INIT, COORD)]


def capture(lines):
    return STANDBY + "\n".join(lines) + "\n"


class CaptureTests(unittest.TestCase):
    def reject(self, text, *, package=True, status=0, hashes=HASHES):
        with self.assertRaises(ValueError):
            standby_capture.verify(text, status, expect_package=package, hashes=hashes)

    def test_independent_results_and_original_lines(self):
        plain = standby_order_report.check(STANDBY, 0)
        self.assertEqual(plain["errors"], [])
        for required, tail in ((False, FOOTER), (True, PACKAGE+FOOTER)):
            result = standby_capture.verify(capture(tail), 0, expect_package=required, hashes=HASHES)
            self.assertEqual(result["standby"], plain)
            self.assertEqual(result["artifacts"], {k: HASHES[k] for k in (ZIP, INIT, COORD)})
            package = result["package"]
            if required:
                self.assertEqual(package["first_line"], len(STANDBY.splitlines())+1)
                self.assertEqual(package["result_line"], len(STANDBY.splitlines())+len(PACKAGE))
                self.assertEqual(package["archive"], HASHES[ZIP])
                self.assertEqual(len(package["members"]), 11)
                self.assertEqual(package["members"]["boot.img"], plain["kit"]["boot"])
                self.assertEqual(package["members"]["volume-0.img"], "3"*64)
            else:
                self.assertIsNone(package)
        self.assertTrue(standby_order_report.check(capture(PACKAGE+FOOTER), 0)["errors"])

    def test_plan_and_enclosing_exit_are_required(self):
        self.reject(capture(FOOTER))
        self.reject(capture(PACKAGE+FOOTER), package=False)
        self.reject(capture(FOOTER), package=None)
        self.reject(capture([PACKAGE[-1]]+FOOTER))
        for required, tail in ((False, FOOTER), (True, PACKAGE+FOOTER)):
            for status in (None, False, "0", 1, -9):
                with self.subTest(status=status, package=required):
                    self.reject(capture(tail), package=required, status=status)

    def test_every_package_and_footer_line_once_in_order(self):
        lines = PACKAGE + FOOTER
        for i in range(len(lines)):
            with self.subTest(line=i):
                self.reject(capture(lines[:i] + lines[i+1:]))
                self.reject(capture(lines[:i+1] + lines[i:]))
                self.reject(capture(lines[:i]))
                if i:
                    self.reject(capture(lines[:i-1] + [lines[i], lines[i-1]] + lines[i+1:]))

    def test_identity_bindings(self):
        text = capture(PACKAGE+FOOTER)
        for path in HASHES:
            with self.subTest(path=path):
                self.reject(text, hashes={k: v for k, v in HASHES.items() if k != path})
                self.reject(text, hashes={**HASHES, path: "0"*64})
        for old, new in (("boot.img "+"b"*64, "boot.img "+"a"*64), ("run.py tools", "wrong.py tools"),
                         ("tools/release.py", "tools/pairing.py"), ("3"*64, "e"*63), ("4"*64, "z"*64),
                         ("f"*64, "e"*64), (INIT, COORD)):
            with self.subTest(old=old):
                self.reject(text.replace(old, new))

    def test_package_cannot_repair_standby(self):
        text = capture(PACKAGE+FOOTER)
        for marker in (fixtures.ABANDONED, fixtures.SAVE, "active pointer replaced", "pending saved",
                       "PASS standby-pending", "two terminals", "cold reads on all three drives"):
            with self.subTest(marker=marker):
                self.reject(text.replace(marker, "", 1))
        self.reject(text.replace("[11, 41, 42]", "[11, 31, 42]"))
        self.reject(text.replace("volume 11", "volume 22"))

    def test_no_unaccounted_tail_or_early_package_records(self):
        for extra in ("", "unrelated text", "PASS unrelated", "FAIL: package", "make: *** error",
                      "python3 tools/test_system.py", "Traceback (most recent call last):"):
            for i in (0, 5, len(PACKAGE), len(PACKAGE+FOOTER)):
                with self.subTest(extra=extra, position=i):
                    lines = PACKAGE+FOOTER
                    self.reject(capture(lines[:i]+[extra]+lines[i:]))
        for item in PACKAGE+FOOTER:
            with self.subTest(early=item):
                self.reject(capture(PACKAGE+FOOTER).replace("pending before", item+"\npending before"))


if __name__ == "__main__":
    unittest.main()
