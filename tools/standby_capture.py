"""Verify one standby capture with a checksum footer and an explicitly planned package check."""
import re

import standby_order_report


ARCHIVE = "build/zosimos-mvp.zip"
FOOTER = (ARCHIVE, "build/mvp-paired/init.elf", "build/mvp-paired/hwcoord.elf")
COPIES = (
    ("run.py", "tools/mvp_vm.py"),
    ("README.md", "docs/guides/getting-started.md"),
    ("interactive.py", "tools/interactive.py"),
    ("pairing.py", "tools/pairing.py"),
    ("provision.py", "tools/provision.py"),
    ("release.py", "tools/release.py"),
    ("presenter-gtk", "build/presenter-gtk"),
    ("presenter-interactive", "build/presenter-interactive"),
)
# Reserve these even inside an unfinished journey. The standalone reader
# intentionally lets ordinary build and device diagnostics pass through.
TRAILER = re.compile(r"(?:Kit|Identical|boot\.img|volume-0\.img|mounts\.json)\b|[0-9a-f]{64}  ")


def verify(text, exit_code, *, expect_package, hashes):
    """Raise ValueError on incomplete or mixed evidence.

    Supply the plan and independent SHA-256 values by source/build path.
    The exit belongs to the whole capture. Never infer the plan from a PASS.
    """
    if type(expect_package) is not bool:
        raise ValueError("specify whether the capture requires a package check")
    lines = text.splitlines()
    start = next((i for i, s in enumerate(lines) if TRAILER.match(s.lstrip())), len(lines))
    standby = standby_order_report.check("\n".join(lines[:start]), exit_code)
    if standby["errors"]:
        raise ValueError("standby capture: " + ", ".join(standby["errors"]))
    last = standby["scenarios"][-1]["result_line"]
    if last != start:
        raise ValueError(f"line {last+1}: unexpected output after standby")

    # Every remaining line belongs to exactly one operation, in original order.
    tail = enumerate(lines[start:], start+1)

    def expected(path):
        digest = hashes.get(path)
        if not isinstance(digest, str) or not re.fullmatch("[0-9a-f]{64}", digest):
            raise ValueError(f"missing or invalid reference digest for {path}")
        return digest

    def take(value):
        number, line = next(tail, ("EOF", ""))
        if line != value:
            raise ValueError(f"line {number}: expected {value!r}, got {line!r}")
        return number

    package = None
    if expect_package:
        first = take(f"Kit {expected(ARCHIVE)}")
        members = {}
        for name, path in COPIES:
            members[name] = expected(path)
            take(f"Identical {name} {path} {members[name]}")
        members["boot.img"] = standby["kit"]["boot"]
        take(f"boot.img {members['boot.img']}")
        # Generated per kit. Retain both recorded hashes even when the ZIP
        # was replaced by a later build and only its earlier digest survives.
        for name in ("volume-0.img", "mounts.json"):
            number, line = next(tail, ("EOF", ""))
            match = re.fullmatch(re.escape(name) + r" ([0-9a-f]{64})", line)
            if not match:
                raise ValueError(f"line {number}: expected {name} digest, got {line!r}")
            members[name] = match[1]
        result = take("PASS complete package contents")
        package = dict(first_line=first, result_line=result, archive=expected(ARCHIVE), members=members)

    artifacts = {path: expected(path) for path in FOOTER}
    for path, digest in artifacts.items():
        take(f"{digest}  {path}")
    for number, line in tail:
        raise ValueError(f"line {number}: unexpected trailing output {line!r}")
    return dict(standby=standby, package=package, artifacts=artifacts, exit_code=exit_code)
