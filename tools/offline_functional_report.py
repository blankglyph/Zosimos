"""Check a standalone functional Make transcript. Never schedule or credit a regression batch."""
import argparse
import json
from pathlib import Path

import regression as r


def suites():
    cases = r.plan()
    # Only the shared controls have identical labels. Their script and target
    # stay distinct even when both sets of observations exist on one revision.
    return {
        "test_system.py": ("test-system", cases["test-system", "test_system.py"]),
        "test_offline_functional.py": ("test-offline-functional", [
            "interrupted save beside blocked greet", *cases["test-offline", "test_offline.py"]]),
        "test_retirement.py": ("test-retirement", cases["test-retirement", "test_retirement.py"]),
    }


def check(text, exit_code):
    expected = suites()
    result = r.match_observations("kit", text, expected)
    # Check recursive Make and Python recipes in one sequence. Match the
    # command word so make[1]: directory notices stay in the raw log only.
    recipes = []
    for line in text.splitlines():
        words = line.split(maxsplit=1)
        if not words:
            continue
        program = Path(words[0]).name
        if program in ("make", "gmake") or program.startswith("python"):
            recipes.append(line)
    if recipes != ["python3 tools/decisions.py check", "python3 tools/test_decisions.py",
                   "python3 tools/test_regression.py",
                   "make MVP_BUILD=paired mvp-binaries",
                   "make local-app APP=examples/greet PACKAGE=build/mvp-paired/greet.pkg",
                   'python3 tools/application.py "examples/greet" "build/mvp-paired/greet.pkg"',
                   "python3 tools/mvp.py image", "python3 tools/test_system.py",
                   "python3 -u tools/test_offline_functional.py", "python3 tools/test_retirement.py"]:
        result["errors"].append(f"unexpected functional Make sequence {recipes}")
    if exit_code:
        result["errors"].append(f"Make exited {exit_code}")
    result["exit_code"] = exit_code
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("exit_code", type=int)
    args = parser.parse_args()
    report = check(args.log.read_text(errors="replace"), args.exit_code)
    print(json.dumps(report, indent=2))
    raise SystemExit(1 if report["errors"] else 0)
