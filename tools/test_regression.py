"""Reporting failures must not turn partial guest work into verified coverage."""
import contextlib
import errno
import io
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import unittest
from unittest.mock import patch
import zipfile

import fixture_io
import list_tests
import offline_functional_report as functional
import regression as r


# How many times each script of the ordinary batch names its kit.
KITS = {"test_boot.py": 1, "test_startup_memory.py": 1, "test_activation.py": 1, "test_pressure.py": 5, "test_recovery.py": 1}


def transcript(batch):
    lines = []
    for (target, script), labels in r.plan().items():
        if target not in r.BATCHES[batch].split():
            continue
        lines.append("python3 tools/"+script)
        if batch == "kit":
            own = {"test_system.py": "b", "test_offline.py": "c", "test_retirement.py": "d"}[script]
            lines += ["Boot SHA-256 "+own*64+" volume "+str(ord(own)), "Shipped kit "+"a"*64+" volume 42"]
        if batch == "ordinary" and script in KITS:
            lines += ["Shipped kit "+"a"*64+" volume 42"]*KITS[script]
        lines.extend("PASS "+label for label in labels)
    return "\n".join(lines)+"\n"


class DiscoveryTests(unittest.TestCase):
    def make(self, *args):
        env = {name: os.environ[name] for name in ("PATH", "HOME") if name in os.environ}
        return subprocess.check_output(["make", "--no-print-directory", *args],
                                       cwd=r.ROOT, env=env, text=True)

    def test_list_matches_report_and_distinguishes_prerequisites(self):
        listing = self.make("list-tests")
        rows = [line.split(maxsplit=3) for line in listing.splitlines() if line.startswith("test")]
        entries = {name: (profile, report) for name, profile, report, _ in rows}
        self.assertEqual(len(entries), len(rows))
        # Cross-check the literal annotations against GNU Make's expanded rules.
        database = self.make("-nrRp", "list-tests")
        self.assertCountEqual(entries, re.findall(r"^(test(?:-[\w-]+)?):(?!=)", database, re.M))
        self.assertEqual({name: batch for name, (_, batch) in entries.items()
                          if batch not in ("Prereq", "Separate")},
                         {name: batch for batch, names in r.BATCHES.items() for name in names.split()})
        self.assertEqual(entries["test-packages"], ("Host", "Prereq"))
        self.assertEqual(entries["test-host"], ("Host", "Separate"))
        self.assertEqual(entries["test-installed-window"], ("Paired", "Separate"))
        self.assertEqual(entries["test-mvp-timing"], ("Timing", "Separate"))

    def test_new_or_ambiguous_suite_cannot_disappear(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "suite.mk"
            for text in ("test-extra: | build", "## Unknown | Example\ntest-extra:",
                         "## Host | First\ntest-extra:\n## Host | Second\ntest-extra:"):
                path.write_text(text)
                with self.subTest(text=text), self.assertRaisesRegex(ValueError, "test-extra"):
                    list_tests.suites([path])

    def test_host_plan_uses_packages_once_without_guest_or_kit(self):
        plan = self.make("-Bn", "test-host")
        self.assertEqual(plan.count("odin test kernel "), 1)
        self.assertIn("test_input_dispatch.py", plan)
        self.assertIn("test tools/client_repaint ", plan)
        for command in ("-target:freestanding", "tools/mvp.py image", "tools/test.py ", "tools/test_system.py"):
            self.assertNotIn(command, plan)


class ReportingTests(unittest.TestCase):
    def test_inventory(self):
        targets = [t for name in (*sum(r.LANES, ()), *r.QUIET) for t in r.BATCHES[name].split()]
        self.assertEqual(len(set(targets)), 30)
        self.assertCountEqual(targets, " ".join(r.BATCHES.values()).split())
        plan = r.plan()
        self.assertEqual(sum(map(len, plan.values())), 946)
        for target in ("test-grid", "test-contention"):
            self.assertEqual(plan[target, "test_contention.py"][-1], "contention-retirement")
        self.assertEqual(r.command("kit")[-3:], ["test-system", "test-offline", "test-retirement"])

    def test_reuse_inventory(self):
        from test_input_reuse import CASES

        labels = list(CASES.values())
        self.assertEqual(r.plan()["test-system", "test_system.py"][-9:-5], labels)
        log = transcript("kit")
        self.assertFalse(r.observations("kit", log)["errors"])
        block = "".join("PASS "+label+"\n" for label in labels)
        self.assertEqual(log.count(block), 1)
        for replacement in ("", block*2, "".join(reversed(block.splitlines(keepends=True)))):
            self.assertTrue(r.observations("kit", log.replace(block, replacement))["errors"])

    def test_selection_inventory(self):
        from test_input_selection import CASES

        labels = list(CASES.values())
        self.assertEqual(r.plan()["test-system", "test_system.py"][-5:], labels)
        log = transcript("kit")
        self.assertFalse(r.observations("kit", log)["errors"])
        block = "".join("PASS "+label+"\n" for label in labels)
        self.assertEqual(log.count(block), 1)
        for replacement in ("", block*2, "".join(reversed(block.splitlines(keepends=True)))):
            self.assertTrue(r.observations("kit", log.replace(block, replacement))["errors"])

    def test_same_count_different_coverage(self):
        log = transcript("kit")
        self.assertFalse(r.observations("kit", log)["errors"])
        for old, new in (("refused origin", "refused twins"), ("volume 42", "volume 43"),
                         ("PASS changed", "SKIP changed"), ("test_system.py", "test_offline.py"),
                         ("Shipped kit a", "Shipped kit b"), ("Shipped kit", "Another line"),
                         ("Boot SHA-256", "Another line"), ("b"*64, "c"*64), (" volume 98", " volume 99"),
                         ("d"*64, "b"*64), (" volume 100", " volume 99"), ("PASS late keyboard", "SKIP late keyboard")):
            with self.subTest(old=old):
                self.assertTrue(r.observations("kit", log.replace(old, new, 1))["errors"])

    def test_every_ordinary_script_uses_the_same_kit(self):
        errors = lambda log: [e for e in r.observations("ordinary", log)["errors"] if "boot identity" in e]
        log = transcript("ordinary")
        self.assertEqual(errors(log), [])
        self.assertEqual(log.count("Shipped kit "), 9)
        line = "Shipped kit "+"a"*64+" volume 42\n"
        for at in range(9):
            before, after = line.join(log.split(line)[:at+1]), line.join(log.split(line)[at+1:])
            for other in ("", line*2, line.replace("a", "b"), line.replace("42", "43")):
                with self.subTest(at=at, other=other):
                    self.assertTrue(errors(before+other+after))

    def test_configuration_is_part_of_the_result(self):
        log = transcript("platform")
        self.assertFalse(r.observations("platform", log)["errors"])
        self.assertTrue(r.observations("platform", log.replace(" --local-timer", ""))["errors"])
        self.assertEqual(r.label("test_activation.py", "before 5 [176, 179]"), "before 5")
        self.assertEqual(r.label("test_startup_memory.py", "boundary 80K refused, 88K starts"), "boundary")

    def test_pressure_requires_distinct_observations(self):
        labels = r.plan()["test-pressure", "test_pressure.py"]
        cases = ("512M-split", "96M-flat", "256M-flat", "96M-flat-coordinator", "256M-flat-coordinator")
        self.assertEqual([label.split()[0] for label in labels], ["pressure-"+name for name in cases])
        expected = {"test_pressure.py": ("test-pressure", labels)}
        def errors(text):
            return r.match_observations("pressure", text, expected)["errors"]

        log = "python3 -u tools/test_pressure.py\n"
        blocks = []
        for index, (variant, label) in enumerate(zip(cases, labels), 1):
            cost, reader = (334, "display") if variant.startswith("96M-") else (1647, "renderer")
            held = f"Held front 1 overlap {cost}\n"
            if variant.endswith("-coordinator"):
                effect = "Restored writer 1 grant 2 focus retained\n"
                refund = f"Returned credit {cost} frames to {reader}\n"
            else:
                effect = f"Live old and replacement fronts 1 102 disjoint, overlap {cost}\n"
                refund = f"Returned overlap {cost} frames after last read\n"
            start = f"Starting pressure-{variant}\n"
            boot = "Boot SHA-256 "+str(index)*64+f" volume {index}\n"
            kit = "Shipped kit "+"a"*64+" volume 42\n"
            finish = "PASS "+label+"\n"
            blocks.append((start, boot, kit, held, effect, refund, finish))
            log += "".join(blocks[-1])
        self.assertFalse(errors(log))
        for i, block in enumerate(blocks):
            whole = "".join(block)
            start, boot, kit, held, effect, refund, finish = block
            wrong = blocks[3 if i < 3 else 1]
            for omit in block:
                with self.subTest(case=i, omit=omit):
                    self.assertTrue(errors(log.replace(whole, whole.replace(omit, ""))))
            for other in (whole*2, whole.replace(effect, effect*2), whole.replace(effect+refund, refund+effect),
                          whole.replace(effect+refund, wrong[4]+wrong[5]), whole.replace(held, held.replace("1 ", "2 ")),
                          whole.replace(effect, effect.replace("102", "1").replace("grant 2", "grant 3")),
                          whole.replace(refund, refund.replace("334", "0").replace("1647", "0"))):
                with self.subTest(case=i, other=other):
                    self.assertTrue(errors(log.replace(whole, other)))
            if i:
                # Move the start up. Everything else, including both PASS
                # lines and all measurements, remains present and ordered.
                prior = blocks[i-1][0]
                overlap = log.replace(start, "").replace(prior, prior+start)
                self.assertTrue(any("overlap" in e for e in errors(overlap)))
        self.assertTrue(errors(log+blocks[-1][5]))
        self.assertTrue(errors(log.replace("frames to renderer", "frames to display")))

    def test_pressure_frame_inventory(self):
        required = set()
        for name in ("512M-split", "96M-flat", "256M-flat"):
            required.add(f"display-offline-pressure-{name}-restored.ppm")
            variants = (name,) if name.endswith("split") else (name, name+"-coordinator")
            for variant in variants:
                for step in ("retained", "repaint", "saved"):
                    required.add(f"display-offline-pressure-{variant}-{step}.ppm")
                required.add(f"display-pressure-{variant}-cold-saved.ppm")
        self.assertCountEqual(r.frames.PRESSURE, required)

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
            self.assertEqual(len(record["cases"]), 4)
            self.assertEqual(record["timeline_sha256"], r.digest(first/"events.jsonl"))
            events = [json.loads(line)["event"] for line in (first/"events.jsonl").read_text().splitlines()]
            self.assertEqual(events, ["start", "suite"] + ["observed"]*4 + ["end"])
            with patch.object(subprocess, "run", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
                r.run_batch(root, "contention", {})
            old, latest = r.attempts(root, "contention")
            self.assertEqual(old, first)
            self.assertTrue((old/"make.log").exists())
            self.assertTrue((latest/"start.json").exists())
            self.assertFalse((latest/"result.json").exists())
            history = r.timeline.incident(root)["latest_closed"]
            self.assertCountEqual([x["state"] for x in history], ["end", "interrupted"])
            self.assertEqual(len({x["attempt"] for x in history}), 2)


class OfflineFunctionalReportTests(unittest.TestCase):
    # The standalone reader requires the unsilenced build, including the nested
    # package recipe. Keep this fixture independent of the Make dry run.
    preamble = (
        "python3 tools/decisions.py check\n"
        "python3 tools/test_decisions.py\n"
        "python3 tools/test_regression.py\n"
        "make MVP_BUILD=paired mvp-binaries\n"
        "make[1]: Entering directory '/tmp/paired build'\n"
        "make[1]: Leaving directory '/tmp/paired build'\n"
        "make local-app APP=examples/greet PACKAGE=build/mvp-paired/greet.pkg\n"
        "make[1]: Entering directory '/tmp/paired build'\n"
        'python3 tools/application.py "examples/greet" "build/mvp-paired/greet.pkg"\n'
        "make[1]: Leaving directory '/tmp/paired build'\n"
        "python3 tools/mvp.py image\n"
    )

    def blocks(self):
        for i, (script, (_, labels)) in enumerate(functional.suites().items(), 1):
            offline = script == "test_offline_functional.py"
            python = "python3 -u" if offline else "python3"
            comma = "" if offline else ","
            lines = [f"{python} tools/{script}", f"Boot SHA-256 {i:064x}{comma} volume {i}",
                     "Shipped kit "+"a"*64+" volume 42"]
            for label in labels:
                stages = " [176, 179, 182, 201, 186, 189]" if label == "storage refused absent" else ""
                lines.append("PASS "+label+stages)
            yield "\n".join(lines)+"\n"

    def setUp(self):
        self.system, self.offline, self.retirement = self.blocks()
        self.log = self.preamble+self.system+self.offline+self.retirement

    def test_ordered_observations(self):
        result = functional.check(self.log, 0)
        self.assertEqual(result["errors"], [])
        self.assertEqual(result["exit_code"], 0)
        expected = [(target, script, label) for script, (target, labels) in functional.suites().items()
                    for label in labels]
        self.assertEqual([(c["target"], c["script"], c["case"]) for c in result["cases"]], expected)
        self.assertEqual(len(set(expected)), len(expected))
        self.assertIn(("test-offline-functional", "test_offline_functional.py",
                       "interrupted save beside blocked greet"), expected)
        lines = self.log.splitlines()
        for case in result["cases"]:
            self.assertEqual(lines[case["line"]-1], "PASS "+case["observed"])

    def test_documented_recipe_order(self):
        # Inspect the real graph. Only recursive Make invocations run under -n.
        # Do not inherit a parent build's target overrides or jobserver.
        env = {name: os.environ[name] for name in ("PATH", "HOME") if name in os.environ}
        plan = subprocess.run(
            ["make", "-n", "-j1", "test-system", "test-offline-functional", "test-retirement"],
            cwd=Path(__file__).resolve().parents[1], env=env, check=True,
            stdout=subprocess.PIPE, text=True)
        def commands(text):
            return [line for line in text.splitlines() if line.startswith(("make ", "python3 "))]
        self.assertEqual(commands(plan.stdout), commands(self.log))

    def test_each_required_recipe_once_in_order(self):
        lines = self.log.splitlines(keepends=True)
        positions = [i for i, line in enumerate(lines) if line.startswith(("make ", "python3 "))]
        for i in positions:
            for copies in (0, 2):
                with self.subTest(recipe=lines[i], copies=copies):
                    changed = "".join(lines[:i]+[lines[i]]*copies+lines[i+1:])
                    self.assertTrue(functional.check(changed, 0)["errors"])
        for i, j in zip(positions, positions[1:]):
            with self.subTest(before=lines[i], after=lines[j]):
                reordered = lines.copy()
                reordered[i], reordered[j] = reordered[j], reordered[i]
                self.assertTrue(functional.check("".join(reordered), 0)["errors"])

    def test_registration_growth(self):
        # Check against the common plan independently of suites(). A new
        # label shared by several scripts must stay distinct under each.
        plan = {key: labels.copy() for key, labels in r.plan().items()}
        shared = [
            ("test-system", "test_system.py", plan["test-system", "test_system.py"]),
            ("test-offline-functional", "test_offline_functional.py", plan["test-offline", "test_offline.py"]),
            ("test-retirement", "test_retirement.py", plan["test-retirement", "test_retirement.py"]),
        ]
        for _, _, labels in shared:
            labels.insert(1, "synthetic addition")
        with patch.object(r, "plan", return_value=plan):
            self.assertTrue(functional.check(self.log, 0)["errors"])
            result = functional.check(self.preamble+"".join(self.blocks()), 0)
        self.assertEqual(result["errors"], [])
        for target, script, labels in shared:
            observed = [c["case"] for c in result["cases"] if (c["target"], c["script"]) == (target, script)]
            # Allow additional functional-only observations between shared ones.
            self.assertEqual([case for case in observed if case in labels], labels)

    def test_missing_or_duplicate_observation(self):
        lines = self.log.splitlines(keepends=True)
        for i, line in enumerate(lines):
            if line.startswith("PASS "):
                for copies in (0, 2):
                    with self.subTest(line=i+1, label=line.strip(), copies=copies):
                        changed = "".join(lines[:i]+[line]*copies+lines[i+1:])
                        self.assertTrue(functional.check(changed, 0)["errors"])

    def test_functional_installation_and_shipped_kit(self):
        # Corrupt only the middle suite. Check each identity field independently.
        for before, after in (("a"*64, "b"*64), ("volume 42", "volume 43"),
                              (f"{2:064x}", f"{1:064x}"), ("volume 2", "volume 1")):
            with self.subTest(field=before):
                changed = self.offline.replace(before, after, 1)
                self.assertTrue(functional.check(self.preamble+self.system+changed+self.retirement, 0)["errors"])

    def test_incomplete_or_reordered_attempt(self):
        # Keep all the labels and command lines for the within-suite swap.
        first, second = [line for line in self.offline.splitlines(keepends=True) if line.startswith("PASS ")][:2]
        attempts = {
            "swapped observations": self.log.replace(first+second, second+first, 1),
            "missing build": self.system+self.offline+self.retirement,
            "interrupted": self.preamble+self.system+self.offline,
            "truncated": self.log[:-3],
            "swapped suites": self.preamble+self.offline+self.system+self.retirement,
            "cleanup failed": self.log+"make: *** [cleanup] Error 1\n",
        }
        for reason, log in attempts.items():
            with self.subTest(reason=reason):
                self.assertTrue(functional.check(log, 0)["errors"])
        for code in (2, -9):
            result = functional.check(self.log, code)
            self.assertEqual(result["exit_code"], code)
            self.assertTrue(result["errors"])

    def test_nested_make_recipes(self):
        lines = self.log.splitlines(keepends=True)
        paired, greet = [line for line in lines if line.startswith("make ")]
        without_notices = "".join(line for line in lines if not line.startswith("make["))
        self.assertEqual(functional.check(without_notices, 0)["errors"], [])
        for recipe in (paired, greet):
            for copies in (0, 2):
                with self.subTest(recipe=recipe, copies=copies):
                    changed = self.log.replace(recipe, recipe*copies, 1)
                    self.assertTrue(functional.check(changed, 0)["errors"])
        # The right submakes in the right relative order still have to
        # precede the package recipe, even when all observations survive.
        late = self.log.replace(greet, "", 1).replace("python3 tools/mvp.py", greet+"python3 tools/mvp.py")
        self.assertTrue(functional.check(late, 0)["errors"])

    def test_unexpected_commands_without_results(self):
        for command in ("make test-compute", "make measure-mvp-host", "make -j1 test-offline",
                        "make local-app APP=examples/compute PACKAGE=build/compute.pkg",
                        "make MVP_BUILD=timing mvp-binaries", "make\ttest-pressure",
                        "python3 tools/test_compute.py", "python3 -u tools/test_offline.py",
                        'python3 tools/application.py "examples/compute" "build/compute.pkg"',
                        "python3 tools/mvp_cadence.py --window", "python3 tools/cadence.py gtk --host both"):
            with self.subTest(command=command):
                errors = functional.check(self.log+command+"\n", 0)["errors"]
                self.assertIn(repr(command), "\n".join(errors))

    def test_no_full_batch_credit(self):
        self.assertNotIn("status", functional.check(self.log, 0))
        self.assertTrue(r.observations("kit", self.log)["errors"])
        full = transcript("kit").replace("python3 tools/test_offline.py", "python3 -u tools/test_offline.py")
        self.assertFalse(r.observations("kit", full)["errors"])
        self.assertTrue(functional.check(self.preamble+full, 0)["errors"])


class FixtureTests(unittest.TestCase):
    def test_restore_truncates_stale_bytes_without_changing_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            disk, source = folder/"disk.img", folder/"source.img"
            disk.write_bytes(b"!"*500000)
            inode = disk.stat().st_ino
            for payload in (bytes(131072), b"x"+bytes(200000), b""):
                source.write_bytes(payload)
                fixture_io.restore_image(source, disk)
                self.assertEqual(disk.read_bytes(), payload)
                self.assertEqual(disk.stat().st_ino, inode)
                with self.assertRaises(shutil.SameFileError):
                    fixture_io.restore_image(disk, disk)
                fixture_io.write_image(disk, payload+b"tail")
                self.assertEqual(disk.read_bytes(), payload+b"tail")
                self.assertEqual(disk.stat().st_ino, inode)

    def test_reserved_images_and_allocation_failures(self):
        import provision
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/"boot.img"
            data = bytes(65536)+b"nonzero"+bytes(131065)
            path.write_bytes(b"original")
            original = provision.look(path)
            for code in (errno.ENOSPC, errno.EDQUOT, errno.EIO):
                with patch.object(provision.os, "posix_fallocate", side_effect=OSError(code, "failed"), create=True):
                    with self.assertRaises(OSError) as caught:
                        provision.replace(path, data, original[1], "test")
                    self.assertEqual(caught.exception.errno, code)
                self.assertEqual(provision.look(path), original)
                self.assertEqual(list(path.parent.iterdir()), [path])
            with patch.object(provision.os, "posix_fallocate", side_effect=OSError(errno.EOPNOTSUPP, "unsupported"), create=True):
                provision.replace(path, data, original[1], "test")
            self.assertEqual(path.read_bytes(), data)
            for payload in (data, bytes(131072), data+b"tail"):
                provision.replace(path, payload, provision.look(path)[1], "test")
                self.assertEqual(path.read_bytes(), payload)

    def test_independent_image_and_tree(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root/"source"
            src.mkdir()
            (src/"launcher").write_bytes(b"test")
            (src/"launcher").chmod(0o700)
            for i, payload in enumerate((b"", bytes(65536), b"head"+bytes(140000)+b"tail",
                                         bytes(131071)+b"1"+bytes(65536))):
                (src/f"{i}.img").write_bytes(payload)
            dest = shutil.copytree(src, root/"copy", copy_function=fixture_io.copy_entry)
            for original in src.iterdir():
                copy = dest/original.name
                self.assertFalse(copy.samefile(original))
                self.assertEqual(copy.stat().st_mode, original.stat().st_mode)
                self.assertEqual(copy.stat().st_mtime_ns, original.stat().st_mtime_ns)
                data = original.read_bytes()
                self.assertEqual(copy.read_bytes(), data)
                with self.assertRaises(FileExistsError):
                    fixture_io.copy_image(original, copy)
                copy.write_bytes(b"new contents")
                self.assertEqual(original.read_bytes(), data)

    def test_repeated_twin_boot_detects_changed_disk(self):
        from test_offline import data_media
        with tempfile.TemporaryDirectory() as tmp, patch("test_offline.recorded_serial", return_value="serial"):
            folder = Path(tmp)
            (folder/"volume-0.img").write_bytes(b"test"+bytes(131072))
            data_media([], folder, "twins")
            twin = folder/"copy.img"
            first = twin.stat()
            data_media([], folder, "twins")
            self.assertEqual(first.st_ctime_ns, twin.stat().st_ctime_ns)
            twin.write_bytes(b"changed")
            with self.assertRaises(AssertionError):
                data_media([], folder, "twins")

    def test_scratch_limits_and_cleanup(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with patch.object(shutil, "disk_usage", side_effect=OSError):
                with fixture_io.scratch(root, 64) as sample:
                    self.assertEqual(sample.parent, root)
                self.assertFalse(sample.exists())
            with fixture_io.scratch(root, fixture_io.RAM_LIMIT+1) as sample:
                self.assertEqual(sample.parent, root)
            with self.assertRaises(KeyboardInterrupt), fixture_io.scratch(root, 64) as sample:
                sample.write_bytes(b"sample")
                raise KeyboardInterrupt
            self.assertFalse(sample.exists())

    def test_write_interval_keeps_cancellations_separate(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
            root = Path(tmp)
            before = dict(write_bytes=50, cancelled_write_bytes=5, device_bytes=100)
            after = dict(write_bytes=150, cancelled_write_bytes=45, device_bytes=0)
            with patch.object(r, "write_counters", return_value=after):
                r.report_writes(root, "start", before, ["kit"])
            log, = root.glob("writes-*.json")
            saved = json.loads(log.read_text())
            self.assertEqual((saved["write_bytes"], saved["cancelled_write_bytes"]), (100, 40))
            self.assertNotIn("device_bytes", saved)


class FrameTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.build = self.root/"build"
        self.build.mkdir()
        self.raw = self.build/"display-editor.ppm"
        self.pixels = b"P6\n2 1\n255\n\0\xff\x80RGB"
        self.raw.write_bytes(self.pixels)
        self.archive = self.build/r.frames.ARCHIVE

    def test_capture_interruption_then_lossless_archive(self):
        path = self.build/"display-new.ppm"
        packed = path.with_suffix(".ppm.gz")
        r.frames.save(path, self.pixels)
        self.assertFalse(path.exists())
        with patch.object(r.frames.os, "replace", side_effect=AssertionError("duplicate write")):
            r.frames.save(path, self.pixels)
        with patch.object(r.frames.os, "replace", side_effect=OSError("full")), self.assertRaises(OSError):
            r.frames.save(path, b"changed")
        self.assertEqual(r.frames.pixels(path), self.pixels)
        r.frames.save(path, self.pixels+b"latest")
        keep = self.build/r.frames.PRESSURE[0]
        r.frames.save(keep, self.pixels)
        self.assertEqual(keep.read_bytes(), self.pixels)
        protected = {"build/"+keep.name}
        names = list(r.frames.candidates(self.root, protected))
        self.assertEqual(names, [self.raw.name, path.name])
        with patch.object(r.frames.os, "fsync", side_effect=OSError("full")), self.assertRaises(OSError):
            r.frames.compact(self.root, names, protected)
        self.assertEqual(r.frames.pixels(path), self.pixels+b"latest")
        self.assertEqual(r.frames.compact(self.root, names, protected), 2)
        self.assertFalse(packed.exists())
        with zipfile.ZipFile(self.archive) as z:
            self.assertEqual(z.read(path.name), self.pixels+b"latest")
            self.assertEqual(z.read(self.raw.name), self.pixels)
        self.assertEqual(keep.read_bytes(), self.pixels)

    def test_damaged_or_ambiguous_capture_never_discarded(self):
        r.frames.save(self.raw, self.pixels)
        packed = self.raw.with_suffix(".ppm.gz")
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            r.frames.compact(self.root, [self.raw.name], {})
        self.raw.unlink()
        packed.write_bytes(packed.read_bytes()[:-2])
        with self.assertRaises(ValueError):
            r.frames.compact(self.root, [self.raw.name], {})
        self.assertTrue(packed.exists())
        self.assertFalse(self.archive.exists())

    def test_private_captures_only_and_no_overwrite(self):
        (self.build/"display-link.ppm").symlink_to(self.raw)
        (self.build/"other.ppm").write_bytes(b"other")
        (self.build/"display-keep.ppm").write_bytes(b"required")
        (self.build/"display-shared.ppm").hardlink_to(self.build/"other.ppm")
        keep = {"build/display-keep.ppm"}
        names = list(r.frames.candidates(self.root, keep))
        self.assertEqual(names, [self.raw.name])
        (self.build/"display-later.ppm").write_bytes(b"new")
        with zipfile.ZipFile(self.archive, "w") as z:
            z.writestr(self.raw.name, self.pixels+b"wrong")
        with self.assertRaisesRegex(ValueError, "round-trip"):
            r.frames.compact(self.root, names, keep)
        with zipfile.ZipFile(self.archive) as z:
            self.assertEqual(z.read(self.raw.name), self.pixels+b"wrong")
        self.assertEqual(self.raw.read_bytes(), self.pixels)
        redirected = self.root/"elsewhere"
        redirected.mkdir()
        (redirected/"build").symlink_to(self.build)
        with self.assertRaisesRegex(ValueError, "redirected"):
            r.frames.compact(redirected, names, keep)

    def test_write_failure_and_interrupted_unlink(self):
        names = [self.raw.name]
        with patch.object(r.frames.os, "fsync", side_effect=OSError("full")), self.assertRaises(OSError):
            r.frames.compact(self.root, names, {})
        self.assertEqual(list(self.build.iterdir()), [self.raw])
        with patch.object(Path, "unlink", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
            r.frames.compact(self.root, names, {})
        self.assertEqual(self.raw.read_bytes(), self.pixels)
        self.assertEqual(r.frames.compact(self.root, names, {}), 1)
        self.assertFalse(self.raw.exists())
        self.assertEqual(r.frames.compact(self.root, names, {}), 0)
        with zipfile.ZipFile(self.archive) as z:
            self.assertEqual(z.read(self.raw.name), self.pixels)

    def test_discard_only_private_make_products(self):
        other = self.root/"shared"
        other.write_bytes(b"shared")
        (self.build/"linked.o").symlink_to(other)
        (self.build/"shared.o").hardlink_to(other)
        (self.build/"tmp").mkdir()
        (self.build/"tmp/zosimos.img").write_bytes(b"temp")
        keep = ["links.log", "volume-0.img", "boot.img", "custom.img", "required.elf", "input.bin",
                "linked.o", "shared.o", "tmp/zosimos.img", self.raw.name]
        for name in keep:
            if not (self.build/name).exists():
                (self.build/name).write_bytes(b"keep")
        discard = ["grid-storage.img", "kernel.elf", "file.o", "appcheck", "zosimos.img"]
        for name in discard:
            (self.build/name).write_bytes(b"make")
        r.finish_storage(self.root, [], {"build/required.elf", "build/input.bin"}, True)
        self.assertTrue(all((self.build/name).exists() for name in keep))
        self.assertTrue(all(not (self.build/name).exists() for name in discard))
        self.assertEqual(other.read_bytes(), b"shared")

    def test_changes_during_compression_are_safe(self):
        product = self.build/"kernel.elf"
        product.write_bytes(b"original")
        def edit(*args):
            product.write_bytes(b"updated")
            (self.build/"new.o").write_bytes(b"new")
        with patch.object(r, "pack_frames", edit), self.assertRaisesRegex(ValueError, "changed"):
            r.finish_storage(self.root, [], set(), True)
        self.assertEqual(product.read_bytes(), b"updated")
        self.assertTrue((self.build/"new.o").is_file())

    def test_failed_make_preserves_pressure_artifacts_and_build(self):
        def fail(command, cwd, **kwargs):
            build = cwd/"build"
            build.mkdir()
            (build/"display-offline-pressure-96M-flat-saved.ppm").write_bytes(self.pixels)
            r.frames.save(build/self.raw.name, self.pixels)
            (build/"test.img").write_bytes(b"scratch")
            return subprocess.CompletedProcess(command, 2)
        (self.root/"source").mkdir()
        r.write(self.root/"snapshot.json", {})
        with patch.object(subprocess, "run", fail), contextlib.redirect_stdout(io.StringIO()):
            r.run_batch(self.root, "ordinary", {})
        first, = r.attempts(self.root, "ordinary")
        rec = json.loads((first/"result.json").read_text())
        self.assertEqual(rec["status"], "failed")
        self.assertEqual(rec["frames"], [self.raw.name])
        build = first/"work/build"
        self.assertTrue((build/"test.img").exists())
        self.assertEqual((build/"display-offline-pressure-96M-flat-saved.ppm").read_bytes(), self.pixels)
        self.assertFalse((build/self.raw.name).exists())
        with zipfile.ZipFile(build/r.frames.ARCHIVE) as z:
            self.assertEqual(z.read(self.raw.name), self.pixels)

    def test_pack_each_finished_attempt_before_retry(self):
        # Exercise run, retry and read-only verification with two short Make transcripts.
        folder = self.root/"run"
        batches = {"ordinary": "test-contention", "kit": r.BATCHES["kit"]}
        cases = {k:v for k,v in r.plan().items() if k[0] in " ".join(batches.values()).split()}
        def freeze(path):
            (path/"source").mkdir(parents=True)
            r.write(path/"snapshot.json", {})
        def make(command, cwd, stdout, **kwargs):
            batch = cwd.parents[1].name
            build = cwd/"build"
            build.mkdir()
            r.frames.save(build/self.raw.name, self.pixels)
            if batch == "ordinary":
                (build/"display-required.ppm").write_bytes(b"required")
            (build/"grid-storage.img").write_bytes(b"make")
            stdout.write(transcript(batch).encode())
            if batch == "ordinary":
                stdout.write((("Shipped kit "+"a"*64+" volume 42\n")*9).encode())
            failed = batch == "kit" and cwd.parent.name == "attempt-0001"
            return subprocess.CompletedProcess(command, 2 if failed else 0)
        def evidence(work, batch):
            hashes = {f"{i}.elf": "guest" for i in range(19)}
            if batch == "ordinary":
                hashes["build/display-required.ppm"] = r.digest(work/"build/display-required.ppm")
            return hashes
        def invoke(action, *args):
            with patch.object(r.sys, "argv", ["regression.py", action, str(folder), *args]):
                r.main()
        ordinary = folder/"ordinary/attempt-0001/work/build"
        failed = folder/"kit/attempt-0001/work/build"
        retry = folder/"kit/attempt-0002/work/build"
        with (patch.object(r, "BATCHES", batches), patch.object(r, "plan", return_value=cases),
              patch.object(r, "freeze", freeze), patch.object(r, "snapshot", return_value={}),
              patch.object(r, "artifacts", evidence), patch.object(subprocess, "run", make),
              contextlib.redirect_stdout(io.StringIO())):
            with self.assertRaisesRegex(ValueError, "incomplete batches: kit"):
                invoke("run")
            self.assertTrue((ordinary/r.frames.ARCHIVE).is_file())
            self.assertFalse((ordinary/"grid-storage.img").exists())
            self.assertTrue((failed/"grid-storage.img").is_file())
            self.assertTrue((failed/r.frames.ARCHIVE).is_file())
            self.assertEqual((ordinary/"display-required.ppm").read_bytes(), b"required")
            (failed/self.raw.name).write_bytes(self.pixels)
            with self.assertRaisesRegex(ValueError, "incomplete batches: kit"):
                invoke("compact")
            self.assertFalse((failed/self.raw.name).exists())
            (ordinary/"grid-storage.img").write_bytes(b"later")
            invoke("retry", "kit")
            for build in (ordinary, failed, retry):
                self.assertFalse((build/self.raw.name).exists())
                with zipfile.ZipFile(build/r.frames.ARCHIVE) as z:
                    self.assertEqual(z.namelist(), [self.raw.name])
                    self.assertEqual(z.read(self.raw.name), self.pixels)
            (retry/self.raw.name).write_bytes(self.pixels)
            invoke("verify")
            self.assertTrue((retry/self.raw.name).exists())
            invoke("compact")
            self.assertFalse((retry/self.raw.name).exists())
            self.assertEqual((ordinary/"grid-storage.img").read_bytes(), b"later")
            (ordinary/"display-required.ppm").write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "incomplete batches: ordinary"):
                invoke("verify")


class TimelineTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.when = "2026-12-23T23:00:00-06:00"

    def journal(self, run, events):
        path = self.root/run/"kit"/"attempt-0001"
        path.mkdir(parents=True)
        r.write(path/"start.json", dict(snapshot=run*64, batch="kit", started="2026-12-24T04:59:00Z"))
        log = path/"events.jsonl"
        with log.open("w") as stream:
            for second, kind, fields in events:
                entry = dict(at=f"2026-12-24T{second}Z", event=kind, line=5, **fields)
                stream.write(json.dumps(entry)+"\n")
        return log

    def test_parallel_as_of_and_support_fields(self):
        for run in ("a", "b"):
            self.journal(run, [
                ("04:59:56", "suite", dict(target="test-offline", script="test_offline.py")),
                ("04:59:58", "scenario", dict(case="storage refused origin")),
                ("05:00:01", "observed", dict(case="storage refused origin")),
                ("05:00:02", "end", {})])
        local = r.timeline.incident(self.root, self.when)
        self.assertEqual(len(local["recent"]), 2)
        for attempt in local["recent"]:
            self.assertEqual(attempt["last_started"], "storage refused origin")
            self.assertNotIn("last_result", attempt)
            self.assertEqual(attempt["start_line"], 5)
        shared = r.timeline.incident(self.root, self.when, support=True)
        self.assertEqual([x["attempt"] for x in shared["recent"]], [x["attempt"] for x in local["recent"]])
        for attempt in shared["recent"]:
            self.assertEqual(set(attempt), {"snapshot", "attempt", "state", "seen", "marker"})
            self.assertEqual(attempt["marker"], "scenario")
        later = r.timeline.incident(self.root/"a", "2026-12-24T05:00:03Z")
        self.assertFalse(later["recent"])
        self.assertEqual(later["latest_closed"][0]["last_result"], "storage refused origin")
        with self.assertRaises(ValueError):
            r.timeline.incident(self.root, "2026-12-24T05:00:00")

    def test_stale_partial_missing_and_broken_journals(self):
        partial = self.journal("a", [("04:59:10", "start", {})])
        with partial.open("ab") as stream:
            stream.write(b'{"event":"end"')
        self.journal("b", []).write_text("bad record\n")
        self.journal("c", []).unlink()
        report = r.timeline.incident(self.root, self.when)
        self.assertFalse(report["recent"] or report["latest_closed"])
        self.assertEqual(len(report["unfinished"]), 1)
        self.assertEqual((report["unreadable"], report["without_journal"]), (1, 1))

    def test_first_error_survives_later_suite(self):
        self.journal("a", [
            ("04:59:51", "suite", dict(target="test-system", script="test_system.py")),
            ("04:59:52", "scenario", dict(case="start")),
            ("04:59:53", "error", {}),
            ("04:59:54", "suite", dict(target="test-offline", script="test_offline.py")),
            ("04:59:59", "heartbeat", {})])
        item, = r.timeline.incident(self.root, self.when)["recent"]
        self.assertEqual(item["target"], "test-offline")
        self.assertEqual(item["first_error"]["target"], "test-system")
        self.assertNotIn("last_started", item)

    def test_capture_only_known_cases_and_complete_lines(self):
        output = io.StringIO()
        suites = {"test_offline.py": ("test-offline", ["return"])}
        monitor = r.timeline.Monitor(suites, r.label, output)
        done = threading.Event()
        done.set()
        source = io.BytesIO(b"python3 tools/test_offline.py\nScenario time private\n"
                            b"Scenario time return\nAssertionError: private\nPASS private\nPASS return")
        monitor.follow(source, done)
        self.assertNotIn("private", output.getvalue())
        events = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual([e["event"] for e in events], ["suite", "scenario", "error", "observed", "partial-line"])
        self.assertEqual(events[1]["line"], 3)
        self.assertEqual(events[3]["case"], "unrecognized")


if __name__ == "__main__":
    unittest.main()
