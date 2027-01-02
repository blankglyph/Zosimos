"""Keep MPL-2.0 files out of the code and data that applications build in.

This reads imports, embedded files and the link command. It cannot tell where
code was copied from.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
# Review the terms of any new input before adding it here and to LICENSING.md.
LINK = ("ld.lld -nostdlib -static --wrap=memcpy -s -T arch/x86_64/user.ld "
        "build/syscall.o build/memcpy.o")
LINKED = ("arch/x86_64/user.ld", "arch/x86_64/syscall.asm", "arch/x86_64/memcpy.asm")
FONT = ROOT / "user/console/ascii.bin"
FONT_USERS = {ROOT / "examples/field", ROOT / "shared/controls"}

COMMENT = re.compile(r'("(?:\\.|[^"\\\n])*"|`[^`]*`)|//[^\n]*|/\*.*?\*/', re.S)
IMPORT = re.compile(r'\bimport\s+(?:\w+\s+)?(?:"([^"]+)"|`([^`]+)`)')
LOAD = re.compile(r'#load\w*\s*\(\s*(?:"([^"]+)"|`([^`]+)`)')


def permissive(text):
    rows = re.findall(r"^\| (`.+`) \| MIT OR Apache-2\.0 \|$", text, re.M)
    return {ROOT / path for row in rows for path in re.findall(r"`([^`]+)`", row)}


def covered(path, allowed):
    return any(path.is_relative_to(p) for p in allowed)


def locate(source, name):
    """What an import or #load path names, or None in an unreviewed collection."""
    collection, separator, rest = name.rpartition(":")
    if not separator:
        return (source.parent / name).resolve()
    return (ROOT / "shared" / rest).resolve() if collection == "os" else None


def problems(source, text, allowed):
    """Everything a source file brings into an application on other terms."""
    code = COMMENT.sub(lambda match: match[1] or " ", text)
    imports, loads = IMPORT.findall(code), LOAD.findall(code)
    if re.search(r"\bforeign\s+import\b", code):
        yield "links a foreign library"
    if len(re.findall(r"#load", code)) != len(loads):
        yield "embeds a file whose name is not a literal"
    for name in map("".join, imports):
        if name.startswith(("base:", "core:")) and ".." not in name:
            continue
        target = locate(source, name)
        if target is None:
            yield f"imports {name} from an unreviewed collection"
        elif not covered(target, allowed):
            yield f"imports {name}, which is MPL-2.0"
    for name in map("".join, loads):
        target = locate(source, name)
        if target == FONT and source.parent in FONT_USERS:
            continue
        if target is None or not covered(target, allowed):
            yield f"embeds {name}, which has other terms"


class LicensingTests(unittest.TestCase):
    def setUp(self):
        self.allowed = permissive((ROOT / "LICENSING.md").read_text())

    def test_the_map_names_real_files(self):
        packages = {"abi", "controls", "heap", "native", "protocol", "selection", "storage", "tiling"}
        expected = {ROOT / "shared" / p for p in packages} | {ROOT / "examples"}
        self.assertEqual(expected | {ROOT / p for p in LINKED}, self.allowed)
        for path in self.allowed:
            self.assertTrue(path.exists(), path)
        for name in ("LICENSE", "LICENSES/MIT.txt", "LICENSES/Apache-2.0.txt", "LICENSES/Unicode-3.0.txt",
                     "user/console/font-license.txt"):
            self.assertTrue((ROOT / name).is_file(), name)
        for folder in FONT_USERS | {ROOT / "examples/notepad"}:
            self.assertIn("user/console/font-license.txt", (folder / "NOTICE.txt").read_text())

    def test_packaged_terms(self):
        from mvp import NOTICES
        files = {str(p.relative_to(ROOT)) for p in (ROOT / "LICENSES").rglob("*") if p.is_file()}
        self.assertEqual(files | {"LICENSE", "LICENSING.md", "user/console/font-license.txt"}, set(NOTICES))
        self.assertEqual(len(NOTICES), len(set(NOTICES)))

    def test_applications_use_only_permissive_code(self):
        sources = [p for root in self.allowed if root.is_dir() for p in root.rglob("*.odin")
                   if not p.stem.endswith("_test")]
        self.assertGreater(len(sources), 0)
        for source in sources:
            with self.subTest(source=str(source.relative_to(ROOT))):
                self.assertEqual([], list(problems(source, source.read_text(), self.allowed)))

    def test_applications_link_only_reviewed_files(self):
        rule = (ROOT / "tools/application.mk").read_text()
        self.assertEqual([f"local-app: export APP_LINK := {LINK}"],
                         [line for line in rule.splitlines() if "APP_LINK" in line])
        for name in LINKED:
            self.assertTrue(covered(ROOT / name, self.allowed), f"{name} is MPL-2.0")

    def test_other_ways_of_bringing_in_code(self):
        source = ROOT / "shared/native/example.odin"
        for text in ('import "os:shape"', '@(require) import s "os:shape"', '@require import "os:shape"',
                     'import "os:abi"; import "os:shape"', "import `os:shape`", 'import "../shape"',
                     'import "vendor:sdl2"', 'foreign import lib "lib.a"', 'foreign import lib { "a.o", "b.o" }',
                     'F :: #load("../../user/console/ascii.bin")', 'F :: #load(NAME, string)',
                     'F :: #load_directory("../shape")', 'import "os:abi/../shape"', 'import "core:../vendor/sdl2"',
                     'F :: #load("os:shape/shape.odin")', 'F :: #load("os:abi/../shape/shape.odin")',
                     'F :: #load("core:os/os.odin")', 'F :: #load_directory("os:shape")'):
            with self.subTest(text=text):
                self.assertTrue(list(problems(source, text, self.allowed)))
        for text in ('import "os:abi"', 'import "core:fmt"', 'import "base:intrinsics"', '// import "os:shape"',
                     '/* #load("x") */', 's := "https://example.org"\nimport "../abi"',
                     'import "os:native/../abi"', 'F :: #load("os:abi/abi.odin")'):
            with self.subTest(text=text):
                self.assertEqual([], list(problems(source, text, self.allowed)))
        nested = ROOT / "shared/native/inner/example.odin"
        self.assertTrue(list(problems(nested, 'import "../../shape"', self.allowed)))


if __name__ == "__main__":
    unittest.main()
