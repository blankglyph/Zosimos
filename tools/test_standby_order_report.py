"""Synthetic transcript tests. Do not import or run the guest fixture."""
import unittest

from standby_order_report import check


RECIPE = "python3 -u tools/test_standby_order.py\n"
PROFILE = "Zosimos Q35 · TCG/max · functional use, no performance guarantee\n"
ABANDONED = "Old pointer answer abandoned during keyboard recovery\n"
SAVE = "Editor save token 9223372036854775821, volume generation 6\n"


def scenario(name, image, drives, extra=""):
    def step(stage):
        return f"{name} {stage} two terminals, greet waiting, three controllers\n"

    return (f"Three-controller mount image {image*64} drives {drives}\n"
            + step("before") + extra + step("keyboard stopped") + step("keyboard replaced")
            + step("saved") + step("documents") + step("archive") + SAVE
            + f"PASS standby-{name} both commands, cancellation and cold reads on all three drives\n")


class StandbyOrderTests(unittest.TestCase):
    start = PROFILE + f"Boot SHA-256 {'a'*64} volume 11\nShipped kit {'b'*64} volume 22\n"
    keyboard = scenario("keyboard", "c", [11, 31, 32])
    active = scenario("active", "d", [11, 41, 42],
                      "active pointer replaced two terminals, greet waiting, three controllers\n")
    pending = scenario("pending", "e", [11, 51, 52], ABANDONED)
    log = start + keyboard + active + pending

    def reject(self, text, status=0):
        self.assertTrue(check(text, status)["errors"])

    def test_direct_and_make(self):
        build = "make[1]: Entering directory 'fixture'\npython3 tools/mvp.py image\n" + RECIPE
        for text in (self.log, build + self.log.replace("Boot SHA", "Workspace prepared\nBoot SHA")):
            report = check(text, 0)
            self.assertEqual(report["errors"], [])
            self.assertEqual(report["target"], "test-standby-order")
            self.assertEqual((report["workspace"]["volume"], report["kit"]["volume"]), (11, 22))
            cases = report["scenarios"]
            self.assertEqual([c["name"] for c in cases], ["keyboard", "active", "pending"])
            self.assertEqual(cases[1]["drives"], [11, 41, 42])
            self.assertEqual(cases[2]["boot"], "e"*64)
            lines = text.splitlines()
            for case in cases:
                self.assertEqual(lines[case["save_line"]-1], SAVE.strip())
                self.assertTrue(lines[case["result_line"]-1].startswith("PASS standby-"+case["name"]))
                self.assertIn(case["name"]+" saved ", lines[case["milestones"]["saved"]-1])
            self.assertEqual(lines[cases[2]["milestones"]["abandoned"]-1], ABANDONED.strip())

    def test_every_record_once_in_order(self):
        records = self.log.splitlines(keepends=True)
        for i in range(len(records)):
            with self.subTest(line=i+1):
                self.reject("".join(records[:i] + records[i+1:]))
                self.reject("".join(records[:i+1] + records[i:]))
                self.reject("".join(records[:i]))
                if i:
                    self.reject("".join(records[:i-1] + [records[i], records[i-1]] + records[i+1:]))

    def test_correct_totals_in_wrong_scenarios(self):
        self.reject(self.start + self.active + self.keyboard + self.pending)
        self.reject(self.start + self.keyboard.replace(SAVE, "") + self.active.replace(SAVE, SAVE*2) + self.pending)
        self.reject(self.start + self.keyboard + self.active + ABANDONED + self.pending.replace(ABANDONED, ""))
        self.reject(self.log.replace("active pointer replaced", "pending pointer replaced"))
        self.reject(self.log.replace("PASS standby-active", "PASS standby-keyboard"))

    def test_mounts_and_workspace(self):
        for old, bad in (("a"*64, "b"*64), ("e"*64, "c"*64), ("d"*64, "a"*64),
                         ("c"*64, "c"*63), ("d"*64, "z"*64), ("volume 22", "volume 11")):
            with self.subTest(bad=bad):
                self.reject(self.log.replace(old, bad))
        for drives in ([11, 41], [11, 41, 42, 43], [41, 11, 42], [22, 41, 42], [11, 41, 41],
                       [11, 11, 42], [11, 41, 31], [11, 22, 42], [11, 0, 42], [11, 41, 1 << 63],
                       "[11, 41, value()]", "[11, True, 42]"):
            with self.subTest(drives=drives):
                self.reject(self.log.replace("[11, 41, 42]", str(drives)))

    def test_terminal_save_and_cold_evidence(self):
        for old, bad in (("two terminals", "one terminal"), ("greet waiting", "greet stopped"),
                         ("three controllers", "two controllers"), ("generation 6", "generation 7"),
                         ("generation 6", "generation 0"), ("9223372036854775821", "13"),
                         ("9223372036854775821", str(1 << 64)), ("cancellation and ", ""),
                         ("cold reads on all three drives", "cold read on one drive")):
            with self.subTest(bad=bad):
                self.reject(self.log.replace(old, bad, 1))

    def test_unsuccessful_or_mixed_attempt(self):
        self.reject("")
        self.reject(self.log + self.log)
        self.reject(RECIPE*2 + self.log)
        self.reject(self.log.replace("TCG/max", "KVM/host"))
        for status in (1, -9, None, False, "0"):
            with self.subTest(status=status):
                self.reject(self.log, status)
        for extra in ("Traceback (most recent call last):", "AssertionError", "FAIL: interrupted",
                      "make[1]: *** [target] Error 2", "PASS unrelated", "python3 tools/test_system.py"):
            with self.subTest(extra=extra):
                self.reject(self.log + extra + "\n")


if __name__ == "__main__":
    unittest.main()
