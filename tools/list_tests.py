"""List explicit Make suites without building, running or certifying any test."""
from pathlib import Path
import re
import sys

import regression


PROFILES = ("Host", "PC", "PC/Q35", "Q35", "Paired", "GTK", "Vulkan", "Timing")
TARGET = re.compile(r"test(?:-[\w-]+)?")


def suites(makefiles):
    """Read one description per target, allowing several prerequisite rules."""
    descriptions, dependencies = {}, {}
    for path in makefiles:
        lines = path.read_text().replace("\\\n", " ").splitlines()
        for i, line in enumerate(lines):
            # The project's test rules use literal target names. Ignore recipes.
            if not line or line.startswith(("#", "\t")):
                continue
            lhs, colon, rhs = line.partition(":")
            if not colon or rhs.startswith("=") or "=" in lhs:
                continue
            for name in lhs.split():
                if not TARGET.fullmatch(name):
                    continue
                dependencies.setdefault(name, set()).update(rhs.partition("#")[0].split())
                if not i or not lines[i-1].startswith("## "):
                    continue
                profile, _, purpose = lines[i-1][3:].partition(" | ")
                if name in descriptions or profile not in PROFILES or not purpose.strip():
                    raise ValueError(f"{path}:{i}: duplicate or invalid description for {name}")
                descriptions[name] = profile, purpose
    missing = dependencies.keys() - descriptions.keys()
    if missing:
        raise ValueError("unclassified test targets: " + ", ".join(sorted(missing)))
    return descriptions, dependencies


def inventory(makefiles):
    descriptions, dependencies = suites(makefiles)
    regression.plan()  # Validate case order and the reporter's own target list.
    direct = {name: batch for batch, names in regression.BATCHES.items() for name in names.split()}
    missing = direct.keys() - descriptions.keys()
    if missing:
        raise ValueError("missing regression targets: " + ", ".join(sorted(missing)))
    included = set(direct)
    pending = list(included)
    while pending:
        for name in dependencies[pending.pop()]:
            if name in descriptions and name not in included:
                included.add(name)
                pending.append(name)

    print(f"{len(descriptions)} suites. The functional report schedules {len(direct)} directly, grouped by batch.")
    print("Prereq = included by a batch target. Separate = run explicitly. No results implied.")
    print(f"{'Make target':<28} {'Profile':<9} {'Report':<12} Purpose")
    for name in sorted(descriptions, key=lambda n: (PROFILES.index(descriptions[n][0]), n)):
        profile, purpose = descriptions[name]
        report = direct.get(name, "Prereq" if name in included else "Separate")
        print(f"{name:<28} {profile:<9} {report:<12} {purpose}")
    print()
    print("Use make -j1 TARGET to run a suite, or make -n TARGET to inspect its commands.")
    print("Host queue comparison     python3 -B tools/test_r3.py NEW_DIRECTORY")
    print("After building the kit    python3 -B tools/test_copies.py --older-record")
    print("See docs/manual/16-testing.md for prerequisites and individual scenarios.")


if __name__ == "__main__":
    try:
        inventory([Path(arg) for arg in sys.argv[1:]])
    except (OSError, ValueError) as error:
        sys.exit(f"list-tests: {error}")
