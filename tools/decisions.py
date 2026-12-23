"""Check decision coverage, generate topic indexes and find rules before editing."""
import argparse
from dataclasses import dataclass
from datetime import date
from functools import lru_cache
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
DESIGN = Path("docs/design")
TOPICS = DESIGN / "topics"
INDEX = Path("docs/manual/17-design-decisions.md")
COVERAGE = DESIGN / "coverage.md"
AUDITS = Path("docs/outputs/decision-audits")
ID = r"(?:[0-9]{3,}|HW-[0-9]{2,})"
LINK = re.compile(r"\[([^\]]+)\]\(([^)]+)\)")
CONCERNS = "Identity Authority State Progress Capacity Recovery Data Input Display Interfaces Hardware Performance Experience".split()
SCOPES = ("live", "partial", "diagnostic", "design", "tentative")
BEGIN = "<!-- decision-index -->"
END = "<!-- /decision-index -->"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def slug(title):
    return re.sub(r"[^\w -]", "", title.lower()).replace(" ", "-")


def rows(text):
    for line in text.splitlines():
        if line.startswith("| "):
            require(line.endswith("|"), f"Incomplete table row: {line[:60]}")
            yield [v.strip() for v in line[1:-1].split("|")]


def unique(items, label):
    result = {}
    for key, value in items:
        require(key not in result, f"Duplicate {label} {key}")
        result[key] = value
    require(result, f"No {label} entries")
    return result


def same(expected, actual, label):
    diff = set(expected) ^ set(actual)
    require(not diff, f"{label} mismatch: {', '.join(sorted(diff))}")


def rules():
    text = (DESIGN / "decisions.md").read_text()
    result = []
    for heading in re.findall(r"^## (\d.*)$", text, re.M):
        match = re.fullmatch(r"(\d{3,}) · (.+)", heading)
        require(match, f"Invalid decision heading: {heading}")
        result.append((match[1], (match[2], "decisions.md#" + slug(heading))))
    for row in rows((DESIGN / "hardware-profiles.md").read_text()):
        if row[0].startswith("HW-"):
            require(re.fullmatch(ID, row[0]) and len(row) == 3 and all(row), f"Invalid hardware row {row[0]}")
            result.append((row[0], (LINK.sub(r"\1", row[1]), "hardware-profiles.md#accepted-choices")))
    records = unique(result, "rule")
    for prefix in ("", "HW-"):
        numbers = sorted(int(k.removeprefix(prefix)) for k in records if k.startswith("HW-") == bool(prefix))
        require(numbers == list(range(1, len(numbers) + 1)) and numbers,
                f"Missing or reused {prefix or 'ADR'} number. Retain superseded records.")
    return records


def manual(records):
    result = []
    for row in rows(INDEX.read_text()):
        if row[0] in {"ADR", "ID", "---"}:
            continue
        key = LINK.sub(r"\1", row[0])
        require(key in records, f"Unknown index entry {key}")
        if not key.startswith("HW-"):
            require(row[0] == f"[{key}](../design/{records[key][1]})", f"{key}: wrong index link")
        require(len(row) == (4 if key.startswith("HW-") else 5) and all(row), f"{key}: incomplete index row")
        tags = row[-1].split(", ")
        require(len(tags) == len(set(tags)) and set(tags) <= set(CONCERNS), f"{key}: invalid Touches {tags}")
        result.append((key, (tags, LINK.sub(r"\1", row[-2]))))
    index = unique(result, "index")
    same(records, index, "Decision index")
    return index


def topic_pages():
    pages = unique(((str(int(p.name.split("-")[0])), p)
                    for p in TOPICS.rglob("*.md") if re.match(r"^\d+-", p.name)), "topic")
    directory = unique(((r[0], r[1]) for r in rows((TOPICS / "README.md").read_text())
                        if r[0].isdigit()), "topic directory")
    same(pages, directory, "Topic directory")
    for n, path in pages.items():
        require(f"({path.relative_to(TOPICS)})" in directory[n] and
                path.read_text().startswith(f"# {n} · "), f"Topic {n}: check directory and title of {path}")
    return pages


@lru_cache(maxsize=None)
def headings(path):
    return {slug(title) for title in re.findall(r"^#+ (.+)$", path.read_text(), re.M)}


def check_links(path, text):
    for _, href in LINK.findall(text):
        if "://" in href or href.startswith("mailto:"):
            continue
        target, _, fragment = href.partition("#")
        dest = (path.parent / target).resolve() if target else path.resolve()
        require(dest.is_relative_to(ROOT) and dest.exists(), f"{path}: missing {href}")
        if fragment and dest.suffix == ".md":
            require(fragment in headings(dest), f"{path}: missing heading {href}")
        elif fragment.startswith("L") and re.fullmatch(r"L\d+(-L\d+)?", fragment):
            require(0 < int(fragment.split("L")[-1]) <= len(dest.read_bytes().splitlines()),
                    f"{path}: missing line {href}")


def paths(field, key, tests=False):
    if field == "-":
        return ()
    links = LINK.findall(field)
    require(links and not LINK.sub("", field).strip(), f"{key}: expected file links in {field}")
    result = []
    for name, href in links:
        path = href.removeprefix("../../")
        p = Path(path)
        require(href == "../../" + path and not p.is_absolute() and ".." not in p.parts and
                p.parts[0] != "docs" and name == p.name and p.is_file(), f"{key}: invalid file {href}")
        if tests:
            require(p.name.startswith("test") or p.stem.endswith("_test") or p.name == "virtio_grid.py",
                    f"{key}: expected a test harness, got {path}")
        result.append(path)
    return tuple(result)


@dataclass
class Entry:
    title: str
    href: str
    concerns: list
    status: str
    topics: set
    scope: str
    sources: tuple
    tests: tuple
    obligation: str


def topic_set(field, pages, label):
    numbers = field.split()
    require(numbers and len(set(numbers)) == len(numbers) and set(numbers) <= pages.keys(),
            f"{label}: invalid topics {field}")
    return set(numbers)


def coverage(pages):
    records = rules()
    index = manual(records)
    routes, data = COVERAGE.read_text().split("## Evidence and obligations")
    areas = {}
    for row in rows(routes):
        if row[0] in {"Source paths", "---"}:
            continue
        require(len(row) == 2 and row[0], f"Invalid source mapping {row}")
        for path in row[0].split():
            require(path not in areas and Path(path).exists(), f"Duplicate or missing source area {path}")
            areas[path] = topic_set(row[1], pages, path)
    # Require a route for each package, including future native source roots.
    for root in Path(".").iterdir():
        if root.name.startswith(".") or root.name in {"build", "scratch", "docs"} or not root.is_dir():
            continue
        for path in root.rglob("*"):
            if path.suffix not in {".odin", ".asm", ".c", ".h", ".py", ".ld"} or not path.is_file():
                continue
            area = path.parts[:2] if len(path.parts) > 2 else path.parts[:1]
            require("/".join(area) in areas,
                    f"Unmapped source area {'/'.join(area)} in {COVERAGE}")
    entries = []
    for row in rows(data):
        if row[0] in {"ID", "---"}:
            continue
        require(len(row) == 6 and all(row), f"Incomplete coverage row {row[0]}")
        label, topics, scope, source, tests, obligation = row
        key = LINK.sub(r"\1", label)
        require(key in records and label == f"[{key}]({records[key][1]})", f"Invalid coverage link {label}")
        require(scope in SCOPES and len(obligation.split()) >= 4, f"{key}: invalid scope or obligation")
        pending = scope in {"design", "tentative"}
        require((source == "-") == pending and (tests == "-") == pending,
                f"{key}: scope requires matching implementation and check fields")
        status = index[key][1].lower()
        if status.startswith(("tentative", "design", "pending", "not implemented", "implemented", "verified")):
            allowed = ("tentative",) if status.startswith("tentative") else (
                ("design",) if status.startswith(("design", "pending", "not implemented")) else ("live", "partial"))
            require(scope in allowed, f"{key}: scope disagrees with manual status")
        entries.append((key, Entry(*records[key], *index[key], topic_set(topics, pages, key),
                                   scope, paths(source, key), paths(tests, key, True), obligation)))
    entries = unique(entries, "coverage")
    same(records, entries, "Coverage")
    same(pages, set().union(*(e.topics for e in entries.values())), "Topics with decisions")
    return entries, areas


def topic_index(number, path, entries):
    original = path.read_text()
    require(original.count(BEGIN) == original.count(END) <= 1, f"{path}: damaged index markers")
    prose = re.sub(f"{BEGIN}.*?{END}", "", original, flags=re.S).rstrip()
    base = "../" * len(path.parent.relative_to(DESIGN).parts)
    selected = {k: e for k, e in entries.items() if number in e.topics}
    cited = set(re.findall(r"decisions.md#(\d{3,})--|\b(HW-\d{2,})\b", prose))
    missing = {a or b for a, b in cited} - selected.keys()
    require(not missing, f"{path}: add topic {number} to {sorted(missing)} in {COVERAGE}")
    lines = [BEGIN, "## Decision coverage", "",
             f"[Code, checks and obligations]({base}coverage.md) · "
             f"Run `python3 tools/decisions.py lookup topic:{number}` for the full list.", ""]
    for scope in SCOPES:
        links = [f"[{k} · {e.title}]({base}{e.href})" for k, e in selected.items() if e.scope == scope]
        if links:
            lines += [f"**{scope.capitalize()}**", "", *["- " + link for link in links], ""]
    return prose + "\n\n" + "\n".join(lines + [END, ""])


def load(update=False):
    headings.cache_clear()
    pages = topic_pages()
    entries, areas = coverage(pages)
    changed = {}
    for n, path in pages.items():
        expected = topic_index(n, path, entries)
        if path.read_text() != expected:
            changed[path] = expected
    for path in [INDEX, COVERAGE, Path("CONTRIBUTING.md"), DESIGN / "decisions.md", DESIGN / "hardware-profiles.md", TOPICS / "README.md", *pages.values()]:
        check_links(path, changed.get(path) or path.read_text())
    if changed and not update:
        raise ValueError(f"Stale topic indexes: {', '.join(map(str, changed))}. Run make index-decisions")
    for path, content in changed.items():
        path.write_text(content)
    return entries, areas, pages


def lookup(entries, areas, selectors):
    direct, related = set(), set()
    for query in selectors:
        if query in entries:
            direct.add(query)
            continue
        if query.startswith("topic:") or query in CONCERNS:
            matched = {k for k, e in entries.items()
                       if query in e.concerns or query.removeprefix("topic:") in e.topics}
            require(matched, f"Unknown topic or concern: {query}")
            direct.update(matched)
            continue
        path = str(Path(query))
        matches = {k for k, e in entries.items()
                   if any(p == path or p.startswith(path + "/") for p in e.sources + e.tests)}
        topics = set()
        for area, numbers in areas.items():
            if path == area or path.startswith(area + "/") or area.startswith(path + "/"):
                topics.update(numbers)
        require(matches or topics, f"No mapping for {query}. Select a topic and register the new area.")
        direct.update(matches)
        related.update(k for k, e in entries.items() if topics & e.topics)
    return direct, related - direct


def describe(key, e):
    print(f"{key}  {e.title} [{e.scope}]  topics {','.join(sorted(e.topics, key=int))}")
    print(f"  {DESIGN}/{e.href}  |  {', '.join(e.concerns)}")
    print(f"  {e.status}")
    if e.sources:
        print(f"  Code: {', '.join(e.sources)}  Checks: {', '.join(e.tests)}")
    print(f"  {e.obligation}")


def audit_queue(entries, folder=AUDITS):
    # Reading or testing a decision never advances its last substantive review.
    last = dict.fromkeys(entries, date.min)
    for report in sorted(folder.glob("*.md")):
        stamp = date.fromisoformat(report.stem)
        require(stamp <= date.today(), f"Future audit date in {report}")
        lines = report.read_text().splitlines()
        for i, line in enumerate(lines):
            if not line.startswith("## "):
                continue
            match = re.fullmatch(r"## (" + ID + r") · (supported|gap|conflict|deferred)", line)
            require(match and match[1] in entries, f"Invalid decision audit in {report}: {line}")
            evidence = next((s for s in lines[i+1:] if s.strip()), "")
            require(evidence and not evidence.startswith("## "), f"Missing findings for {line} in {report}")
            last[match[1]] = max(last[match[1]], stamp)
    return sorted(last, key=last.get)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check")
    commands.add_parser("index")
    find = commands.add_parser("lookup")
    find.add_argument("selectors", nargs="+", help="topic:14, 025, HW-09, Recovery or a source/test path")
    audit = commands.add_parser("audit")
    audit.add_argument("--count", type=int, default=8)
    args = parser.parse_args()
    entries, areas, pages = load(args.command == "index")
    print(f"{len(entries)} decisions across {len(pages)} topics. See {COVERAGE} and {INDEX}.")
    if args.command == "lookup":
        direct, related = lookup(entries, areas, args.selectors)
        for key in entries:
            if key in direct:
                describe(key, entries[key])
        if related:
            print("Related rules by source area. Check applicable contracts and shared callers:")
            for key, entry in entries.items():
                if key in related:
                    print(f"  {key}  {entry.title} [{entry.scope}]")
    if args.command == "audit":
        require(args.count > 0, "Audit count must be positive")
        print("Oldest reviews first. Inspect callers and evidence as described in CONTRIBUTING.md.")
        for key in audit_queue(entries)[:args.count]:
            describe(key, entries[key])


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(f"Decision coverage: {error}")
