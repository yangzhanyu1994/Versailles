#!/usr/bin/env python3
"""Refresh translated literal candidates against the pinned audit baseline."""
import csv
from collections import Counter
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BASE = "1b66a5ec2818678495bb4e4aa53fdbfe0c122ca0"
AUDIT = ROOT / "docs/zh-CN/audit.csv"
PAIR = re.compile(r'(?:appText|localizedText)\("[^"\n]*", "[^"\n]*"')


def refresh():
    with AUDIT.open(encoding="utf-8-sig", newline="") as source:
        rows = list(csv.reader(source))
    files = {}
    for row in rows[1:]:
        _, filename, line, column, category, state, *_ = row
        if category not in ("appText", "localizedText") or state != "待审":
            continue
        if filename not in files:
            baseline = subprocess.check_output(
                ["git", "show", BASE + ":" + filename], cwd=ROOT, text=True
            )
            files[filename] = (baseline.splitlines(), (ROOT / filename).read_text())
        before, current = files[filename]
        pair = PAIR.match(before[int(line) - 1][int(column) - 1:])
        if pair:
            calls = re.findall(re.escape(pair[0]) + r'([^\n]*)', current)
            if len(calls) == 1:
                translation = re.match(r', chinese: "([^"]+)"', calls[0])
                if translation:
                    row[5:7] = ["已译待验", translation[1]]
    with AUDIT.open("w", encoding="utf-8-sig", newline="") as output:
        csv.writer(output, lineterminator="\n").writerows(rows)
    print(dict(Counter(row[5] for row in rows[1:])))


if __name__ == "__main__":
    refresh()
