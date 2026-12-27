#!/usr/bin/env python3
"""Compare two bug reports: is the newer version better or worse?

    python3 scripts/compare_reports.py old/addioCable-bugreport.txt new/addioCable-bugreport.txt

Runs on a computer, not in the car. It reads the overview at the top of each report ("Problems found",
"Start times", "Drives"). A report also has the boots before the last one, so a boot that is in both counts
only for the old one.
"""
import re
import statistics
import sys

STEPS = ["bridge", "driver", "hotspot", "phone on Bluetooth", "phone dialled", "session", "picture", "audio"]
UNIT = {"s": 1, "min": 60, "h": 3600}


def seconds(text):
    number, unit = text.split()
    return float(number) * UNIT[unit]


def read(path):
    with open(path, encoding="utf-8", errors="replace") as file:
        text = file.read()
    boots, problems, drives, versions = {}, [], {}, {}
    for section, body in re.findall(r"^== (Problems found|Start times|Drives) \([^\n]*\n(.*?)(?=^==|\Z)", text, re.M | re.S):
        for line in body.splitlines():
            if section == "Start times" and line.startswith("boot "):
                name = line[5:].split("  ")[0]
                boots[name] = {s: float(m[1]) for s in STEPS if (m := re.search(rf"  {s} (\d+(?:\.\d+)?)", line))}
                if m := re.search(r"  addioCable (\S+)", line):
                    versions[name] = m[1]
            elif section == "Problems found" and line.startswith("- "):
                when, _, what = line[2:].partition("  ")
                problems.append((when, what))
            elif section == "Drives" and line.startswith("drive "):
                name = line[6:].split("  ")[0]
                ran = re.search(r" for ([\d.]+ (?:s|min|h))\b", line)
                cuts = re.search(r"interrupted (\d+)x", line)
                drives[name] = (seconds(ran[1]) if ran else 0, int(cuts[1]) if cuts else 0)
    if not boots:
        sys.exit(f"{path}: no start times found (a report of addioCable v1.2.64 or later is needed)")
    return {"boots": boots, "problems": problems, "drives": drives, "versions": versions}


def kind(problem):
    """The same problem with other numbers counts as the same."""
    text = re.sub(r"\([^)]*\d[^)]*\)", "", problem)
    text = re.sub(r"\b\d+(?:\.\d+)?%?(?: (?:s|min|h|ms)\b)?", "N", text)
    return re.sub(r"\s+(?=[ ,])", "", text).split(": ")[0].split(", as it does")[0].strip(" ,")


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    old, new = read(sys.argv[1]), read(sys.argv[2])
    for name in old["boots"]:
        new["boots"].pop(name, None)
        new["drives"].pop(name, None)
        new["versions"].pop(name, None)
    seen = set(old["boots"])
    new["problems"] = [p for p in new["problems"] if p[0] not in seen]
    if not new["boots"]:
        sys.exit("The new report has no boot that is not in the old one as well.")

    for label, report in (("old", old), ("new", new)):
        print(f"{label}: {len(report['boots'])} boots, addioCable {', '.join(sorted(set(report['versions'].values()))) or 'unknown'}")
    print("\nSeconds since power-on, median (number of boots)")
    print(f"{'':20}{'old':>14}{'new':>14}{'change':>10}")
    for step in STEPS:
        a, b = ([boot[step] for boot in r["boots"].values() if step in boot] for r in (old, new))
        cells = [f"{statistics.median(v):.1f} ({len(v)})" if v else "-" for v in (a, b)]
        change = f"{statistics.median(b) - statistics.median(a):+.1f}" if a and b else ""
        print(f"{step:20}{cells[0]:>14}{cells[1]:>14}{change:>10}")

    print("\nDrives")
    for label, report in (("old", old), ("new", new)):
        ran = sum(d[0] for d in report["drives"].values())
        cuts = sum(d[1] for d in report["drives"].values())
        rate = f", {cuts / (ran / 3600):.1f} per hour" if ran >= 1800 else ""
        print(f"{label}: {ran / 60:.0f} min connected, interrupted {cuts}x{rate}")

    print("\nProblems (old -> new)")
    counts = {}
    for i, report in enumerate((old, new)):
        for _, what in report["problems"]:
            counts.setdefault(kind(what), [0, 0])[i] += 1
    for what, (a, b) in sorted(counts.items(), key=lambda item: item[1][0] - item[1][1]):
        note = "gone" if not b else "new" if not a else ""
        print(f"{a:3} -> {b:<3} {what}{'  [' + note + ']' if note else ''}")
    if not counts:
        print("none in either")
    if min(len(old["boots"]), len(new["boots"])) < 3:
        print("\nFewer than 3 boots on one side: small differences can be chance.")


if __name__ == "__main__":
    main()
