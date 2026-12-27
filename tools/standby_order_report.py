"""Check one standalone test-standby-order transcript. No regression batch credit."""
import argparse
import json
from pathlib import Path
import re


# Keep diagnostic and build chatter out of the sequence, but retain malformed
# records, other test results and failures, even after the last cold read.
RECORD = re.compile(
    r"python3 .*tools/test_|Zosimos Q35|Boot SHA|Shipped kit|Three-controller|"
    r"(?:keyboard|active|pending)\b|.* two terminals, greet waiting, three controllers|"
    r"Old pointer answer|Editor save|PASS\b|FAIL|ERROR|Traceback|AssertionError|make(?:\[\d+\])?: \*\*\*"
)
DIGEST = r"([0-9a-f]{64})"
NUMBER = r"([1-9][0-9]{0,19})"


def _observations(text):
    lines = text.splitlines()
    records = ((i, line) for i, line in enumerate(lines, 1) if RECORD.match(line.lstrip()))

    def take(label, pattern=None):
        line, value = next(records, ("EOF", ""))
        match = re.fullmatch(pattern or re.escape(label), value)
        if not match:
            raise ValueError(f"line {line}: expected {label}, got {value!r}")
        return line, match.groups()

    # A direct capture starts at select_profile(). Make also echoes the recipe.
    recipe = "python3 -u tools/test_standby_order.py"
    if recipe in lines:
        take(recipe)
    take("Zosimos Q35 · TCG/max · functional use, no performance guarantee")
    boots, volumes = set(), set()

    def fresh(line, boot, ids):
        if boot in boots:
            raise ValueError(f"line {line}: repeated boot image")
        boots.add(boot)
        for identity in ids:
            if identity in volumes or identity >= 2**63:
                raise ValueError(f"line {line}: repeated or invalid volume {identity}")
            volumes.add(identity)

    def identity(label):
        line, (boot, volume) = take(label, f"{label} {DIGEST} volume {NUMBER}")
        fresh(line, boot, [int(volume)])
        return dict(line=line, boot=boot, volume=int(volume))

    workspace = identity("Boot SHA-256")
    kit = identity("Shipped kit")
    scenarios = []
    for name in ("keyboard", "active", "pending"):
        mount = rf"Three-controller mount image {DIGEST} drives \[{NUMBER}, {NUMBER}, {NUMBER}\]"
        line, (boot, *ids) = take(f"{name} mount", mount)
        drives = list(map(int, ids))
        # Each Kit copies the installed primary. Only documents and archive are new.
        if drives[0] != workspace["volume"]:
            raise ValueError(f"line {line}: {name} lost the workspace volume")
        fresh(line, boot, drives[1:])
        steps = {}

        def together(stage):
            steps[stage], _ = take(f"{name} {stage} two terminals, greet waiting, three controllers")

        together("before")
        if name == "active":
            together("pointer replaced")
        if name == "pending":
            steps["abandoned"], _ = take("Old pointer answer abandoned during keyboard recovery")
        for stage in ("keyboard stopped", "keyboard replaced", "saved", "documents", "archive"):
            together(stage)

        # check_saved runs after the cold reads. The copies may share a token.
        save, fields = take(f"{name} editor save", f"Editor save token {NUMBER}, volume generation {NUMBER}")
        token, generation = map(int, fields)
        if not (2**63 < token < 2**64 and 1 < generation < 2**64):
            raise ValueError(f"line {save}: invalid editor token or generation")
        if scenarios and generation != scenarios[0]["generation"]:
            raise ValueError(f"line {save}: copies disagree on the saved generation")
        result, _ = take(f"PASS standby-{name} both commands, cancellation and cold reads on all three drives")
        scenarios.append(dict(name=name, mount_line=line, boot=boot, drives=drives, milestones=steps,
                              save_line=save, token=token, generation=generation, result_line=result))

    for line, value in records:
        raise ValueError(f"line {line}: unexpected record {value!r}")
    return dict(workspace=workspace, kit=kit, scenarios=scenarios)


def check(text, exit_code):
    report = dict(target="test-standby-order", exit_code=exit_code, errors=[])
    if type(exit_code) is not int or exit_code != 0:
        report["errors"].append(f"expected a recorded exit of 0, got {exit_code!r}")
    try:
        report.update(_observations(text))
    except ValueError as error:
        report["errors"].append(str(error))
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("exit_code", type=int)
    args = parser.parse_args()
    report = check(args.log.read_text(), args.exit_code)
    print(json.dumps(report, indent=2))
    raise SystemExit(1 if report["errors"] else 0)
