"""Exercise the contributor workflow in a disposable, independent source tree."""
from contextlib import chdir
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import patch

import decisions as d
# Run with the decision checks. The saved evidence readers pin the Make recipe.
from test_licensing import LicensingTests


class DecisionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Use the real tables, but no guest artifacts or private material.
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name).resolve()
        routes = d.COVERAGE.read_text().split("## Evidence and obligations")[0]
        roots = {Path(p).parts[0] for row in d.rows(routes) for p in row[0].split() if Path(p).is_dir()}
        for item in ("docs/design", "docs/manual", "docs/guides", "docs/code", *roots):
            shutil.copytree(d.ROOT / item, cls.root / item,
                            ignore=shutil.ignore_patterns("__pycache__", "*.private.md", "desktop-roadmap.md"))
        for item in ("Makefile", "README.md", "CONTRIBUTING.md", "LICENSING.md", "docs/README.md"):
            shutil.copyfile(d.ROOT / item, cls.root / item)
        cls.enterClassContext(chdir(cls.root))
        cls.enterClassContext(patch.object(d, "ROOT", cls.root))

    def edit(self, path, old, new):
        text = path.read_text()
        self.assertIn(old, text)
        self.addCleanup(path.write_text, text)
        path.write_text(text.replace(old, new, 1))

    def test_cross_system_lookup(self):
        entries, areas, _ = d.load()
        direct, related = d.lookup(entries, areas, ["user/files/saving.odin"])
        self.assertTrue({"071", "077"} <= direct)
        self.assertIn("025", related | direct)
        for term in ("topic:25", "topic:34", "Capacity", "user/init/power.odin"):
            self.assertIn("130", d.lookup(entries, areas, [term])[0])
        self.assertIn("HW-16", d.lookup(entries, areas, ["tools/test_system.py"])[0])
        with self.assertRaisesRegex(ValueError, "No mapping"):
            d.lookup(entries, areas, ["unknown/package"])

    def test_action_grants_follow_the_whole_launch_path(self):
        # A design can surface through its topic until it has a live caller.
        entries, areas, _ = d.load()
        for term in ("topic:17", "topic:22", "topic:24", "topic:34", "Authority", "Interfaces",
                     "tools/application.py", "shared/application/package.odin",
                     "shared/protocol/package.odin", "shared/store/registration.odin",
                     "user/shell/namespace.odin", "user/init/main.odin", "user/init/window.odin",
                     "user/compositor/chosen_file.odin"):
            with self.subTest(term=term):
                direct, related = d.lookup(entries, areas, [term])
                self.assertIn("189", direct | related)

    def test_memory_charges_follow_service_work_and_retirement(self):
        entries, areas, _ = d.load()
        for term in ("topic:6", "topic:7", "topic:11", "topic:25", "topic:35",
                     "Identity", "Authority", "Capacity", "Recovery", "Interfaces",
                     "kernel/memory_object.odin", "kernel/reservation.odin",
                     "kernel/bulk.odin", "user/init/main.odin", "shared/abi/abi.odin"):
            with self.subTest(term=term):
                direct, related = d.lookup(entries, areas, [term])
                self.assertIn("175", direct | related)

    def test_missing_duplicate_and_bad_links(self):
        pages = d.topic_pages()
        row = next(line for line in d.COVERAGE.read_text().splitlines() if line.startswith("| [071]"))
        for replacement, error in (
            ("", "Coverage mismatch"), (row + "\n" + row, "Duplicate"),
            (row.replace("14 17", "999 17"), "invalid topics"),
            (row.replace("tools/test_grid.py", "tools/test_missing.py"), "invalid file"),
            (row.replace("user/shell/save_as.odin", "user/shell/missing.odin"), "invalid file"),
            (row.replace("live", "design"), "matching implementation"),
            (row.rsplit(" | ", 1)[0] + " | |", "Incomplete"),
        ):
            with self.subTest(error=error):
                with patch.object(d, "COVERAGE", Path("broken.md")):
                    d.COVERAGE.write_text(Path("docs/design/coverage.md").read_text().replace(row, replacement))
                    with self.assertRaisesRegex(ValueError, error):
                        d.coverage(pages)
        with self.assertRaisesRegex(ValueError, "missing heading"):
            d.check_links(d.INDEX, "[bad](../design/decisions.md#missing)")
        self.edit(d.INDEX, "Interfaces, Hardware |", "MissingTag |")
        with self.assertRaisesRegex(ValueError, "Touches"):
            d.manual(d.rules())

    def test_private_regions_and_independent_objects_are_discoverable(self):
        entries, areas, _ = d.load()
        for term in ("topic:3", "topic:6", "topic:19", "topic:22", "topic:23",
                     "topic:35", "Identity", "Authority", "State", "Interfaces",
                     "kernel/task.odin", "kernel/memory.odin", "kernel/memory_object.odin",
                     "kernel/syscall.odin", "shared/abi/abi.odin", "user/init/main.odin"):
            with self.subTest(term=term):
                direct, related = d.lookup(entries, areas, [term])
                self.assertIn("175", direct | related)
        d.check_links(d.INDEX, "[Regions](../design/decisions.md#private-regions-and-independent-memory-objects)")

    def test_new_topic_package_and_decision(self):
        root = Path("user/future_fixture")
        root.mkdir()
        self.addCleanup(shutil.rmtree, root)
        (root / "main.odin").write_text("package future_fixture\n")
        with self.assertRaisesRegex(ValueError, "Unmapped source"):
            d.load()
        topic = d.TOPICS / "a-kernel-core/999-future-fixture.md"
        topic.write_text("# 999 · Future fixture\n")
        self.addCleanup(topic.unlink)
        self.edit(d.TOPICS / "README.md", "## Topics\n",
                  "## Topics\n\n| 999 | [Fixture](a-kernel-core/999-future-fixture.md) | Design | Test |\n")
        self.edit(d.COVERAGE, "| Source paths | Topics |", "| Source paths | Topics |\n| user/future_fixture | 999 |")
        with self.assertRaisesRegex(ValueError, "Topics with decisions"):
            d.load()
        next_id = f"{1 + max(int(k) for k in d.rules() if k.isdigit()):03d}"
        self.edit(d.DESIGN / "decisions.md", "## Project policy",
                  f"## {next_id} · Future rule\n\nPreserve future choices.\n\n## Project policy")
        with self.assertRaisesRegex(ValueError, "index mismatch"):
            d.load()
        self.edit(d.INDEX, "## 17.3", f"| [{next_id}](../design/decisions.md#{next_id}--future-rule) | "
                  "Future rule | Guide | Design only | State |\n\n## 17.3")
        self.edit(d.COVERAGE, "| [001]", f"| [{next_id}](decisions.md#{next_id}--future-rule) | 999 | design | "
                  "- | - | Verify the new contract. |\n| [001]")
        with self.assertRaisesRegex(ValueError, "Stale topic"):
            d.load()
        d.load(update=True)
        entries, areas, _ = d.load()
        self.assertIn(f"{next_id} · Future rule", topic.read_text())
        self.assertIn(next_id, d.lookup(entries, areas, [str(root)])[1])

    def test_resource_groups_follow_work_across_subsystems(self):
        entries, areas, _ = d.load()
        for term in ("topic:4", "topic:5", "topic:6", "topic:13", "topic:25", "topic:27",
                     "Authority", "Capacity", "Recovery", "kernel/task.odin",
                     "user/init/process.odin", "shared/render/budget.odin",
                     "user/filesystem/main.odin", "shared/native/events.odin"):
            with self.subTest(term=term):
                direct, related = d.lookup(entries, areas, [term])
                self.assertIn("171", direct | related)

    def test_memory_preparation_and_fault_rules(self):
        entries, areas, _ = d.load()
        for term in ("topic:3", "topic:6", "topic:9", "topic:23", "topic:29", "topic:30",
                     "topic:35", "Progress", "Capacity", "Recovery", "Interfaces",
                     "kernel/syscall.odin", "kernel/task.odin", "kernel/memory.odin"):
            with self.subTest(term=term):
                direct, related = d.lookup(entries, areas, [term])
                self.assertIn("175", direct | related)
        d.check_links(d.INDEX, "[Preparation](../design/decisions.md#preparing-memory-and-handling-faults)")

    def test_review_rotation(self):
        folder = Path("audit")
        folder.mkdir()
        (folder / "2020-01-01.md").write_text("## 001 · gap\nCaller and evidence still missing.\n")
        entries = ["001", "HW-01", "002"]
        self.assertEqual(d.audit_queue(entries, folder), ["HW-01", "002", "001"])
        (folder / "2020-01-02.md").write_text("## 099 · supported\n")
        with self.assertRaisesRegex(ValueError, "Invalid decision audit"):
            d.audit_queue(entries, folder)


if __name__ == "__main__":
    unittest.main()
