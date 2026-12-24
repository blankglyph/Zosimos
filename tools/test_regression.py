"""Reporting failures must not turn partial guest work into verified coverage."""
import contextlib
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import regression as r


def transcript(batch):
    lines = []
    for (target, script), labels in r.plan().items():
        if target not in r.BATCHES[batch].split():
            continue
        lines.append("python3 tools/"+script)
        if batch == "kit":
            lines.append("Boot SHA-256 "+"a"*64+" volume 42")
        lines.extend("PASS "+label for label in labels)
    return "\n".join(lines)+"\n"


class ReportingTests(unittest.TestCase):
    def test_inventory(self):
        targets = [t for name in (*sum(r.LANES, ()), *r.QUIET) for t in r.BATCHES[name].split()]
        self.assertEqual(len(set(targets)), 26)
        self.assertCountEqual(targets, " ".join(r.BATCHES.values()).split())
        self.assertEqual(sum(map(len, r.plan().values())), 400)
        self.assertEqual(r.command("kit")[-2:], ["test-system", "test-offline"])

    def test_same_count_different_coverage(self):
        log = transcript("kit")
        self.assertFalse(r.observations("kit", log)["errors"])
        for old, new in (("refused origin", "refused twins"), ("volume 42", "volume 43"),
                         ("PASS changed", "SKIP changed"), ("test_system.py", "test_offline.py")):
            with self.subTest(old=old):
                self.assertTrue(r.observations("kit", log.replace(old, new, 1))["errors"])

    def test_configuration_is_part_of_the_result(self):
        log = transcript("platform")
        self.assertFalse(r.observations("platform", log)["errors"])
        self.assertTrue(r.observations("platform", log.replace(" --local-timer", ""))["errors"])
        self.assertEqual(r.label("test_activation.py", "before 5 [176, 179]"), "before 5")
        self.assertEqual(r.label("test_startup_memory.py", "boundary 80K refused, 88K starts"), "boundary")

    def test_pressure_requires_distinct_observations(self):
        log = transcript("ordinary")
        for case in ("512M-split", "96M-flat", "256M-flat"):
            prefix = "pressure-"+case
            evidence = "Starting "+prefix+"\nHeld front 1\n"
            if case == "512M-split":
                evidence += "Live old and replacement fronts 1 102 disjoint\n"
            log = log.replace("PASS "+prefix, evidence+"PASS "+prefix)
        with patch.object(r, "plan", return_value=r.plan()), patch.dict(r.BATCHES, {"pressure": "test-pressure"}):
            section = "python3 tools/test_pressure.py"+log.split("tools/test_pressure.py")[1].split("python3")[0]
            self.assertFalse(r.observations("pressure", section)["errors"])
            self.assertTrue(r.observations("pressure", section.replace("Live old", "Skipped old"))["errors"])

    def test_failed_exit_retry_and_interruption(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
            root = Path(tmp)
            (root/"source").mkdir()
            (root/"snapshot.json").write_text("{}")
            def finish(command, stdout, **kwargs):
                stdout.write(transcript("contention").encode())
                return subprocess.CompletedProcess(command, 2)
            with patch.object(subprocess, "run", finish):
                r.run_batch(root, "contention", {})
            first, = r.attempts(root, "contention")
            record = json.loads((first/"result.json").read_text())
            self.assertEqual(record["status"], "failed")
            self.assertEqual(len(record["cases"]), 3)
            with patch.object(subprocess, "run", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
                r.run_batch(root, "contention", {})
            old, latest = r.attempts(root, "contention")
            self.assertEqual(old, first)
            self.assertTrue((old/"make.log").exists())
            self.assertTrue((latest/"start.json").exists())
            self.assertFalse((latest/"result.json").exists())


if __name__ == "__main__":
    unittest.main()
