#!/usr/bin/env python3
"""Runs the timing tests one at a time and reports their budgets (D754).

  scripts/test-timing.py              one run: each test that misses a budget is a GitHub
                                      warning, and the script succeeds (ci.yml)
  scripts/test-timing.py --enforce 3  three runs: a table of the figures, and the script
                                      fails when one budget is missed in two or more (perf.yml)

The tests are the `TIMED` list in .github/workflows/ci.yml, read from there.

A budget is an expectation whose comment comes from `timed(...)` (Tests/TimingBudget). Either
way the script fails when anything else is wrong: a failed expectation that isn't a budget, an
error thrown, a build that fails, a test process that crashes or stops before its end, or no
tests at all.
"""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

STARTED = re.compile(r"^◇ Test (?!run |case )(\S+\(.*?\)) started\.")
ENDED = re.compile(r"^(?:✔|✘|➜) Test (?!run |case )(\S+\(.*?\)) (?:with .*? )?(passed|failed|skipped)\b")
ISSUE = re.compile(r"^✘ Test (?!run |case )(\S+\(.*?\)) recorded an issue\b.*? at \S+?:\d+:\d+: (.*)")
RUN_ENDED = re.compile(r"^(?:✔|✘) Test run with \d+ tests?\b")
FIGURE = re.compile(r"^TIMING-BUDGET (.+?) \| (.+) \| (\S+) \| (\S+)$")
MISSED = re.compile(r"^↳ budget: (.+) \| (\S+) \| (\S+)$")


def timed_list():
    """The `TIMED` filter in ci.yml: the line after `TIMED: >-`."""
    lines = open(os.path.join(ROOT, ".github/workflows/ci.yml"), encoding="utf-8").read().splitlines()
    for i, line in enumerate(lines[:-1]):
        if line.strip() == "TIMED: >-" and lines[i + 1].strip():
            return lines[i + 1].strip()
    sys.exit("test-timing: no TIMED list in ci.yml")


class Run:
    """What one run's output says."""

    def __init__(self, lines, status):
        self.figures = {}  # (test, what): (value, limit), every budget checked
        self.missed = {}  # the same, for those missed
        self.wrong = []  # anything that isn't a missed budget
        started, ended, failed = [], [], set()
        begun = finished = 0
        issue = None  # an issue whose comment hasn't come yet
        issues = set()

        def close():
            if issue:
                self.wrong.append(f"{issue[0]}: {issue[1]}")

        for line in lines:
            line = line.rstrip("\n")
            if issue:
                if m := MISSED.match(line):
                    self.missed[issue[0], m[1]] = (float(m[2]), float(m[3]))
                    issue = None
                    continue
                if not line.startswith("↳"):
                    close()
                    issue = None
            if m := ISSUE.match(line):
                issue = (m[1], m[2])
                issues.add(m[1])
            elif m := STARTED.match(line):
                started.append(m[1])
            elif m := ENDED.match(line):
                if m[2] == "failed":
                    failed.add(m[1])
                if m[2] != "skipped":
                    ended.append(m[1])
            elif line.startswith("◇ Test run started"):
                begun += 1
            elif RUN_ENDED.match(line):
                finished += 1
            elif m := FIGURE.match(line):
                self.figures[m[1], m[2]] = (float(m[3]), float(m[4]))
            elif line.startswith("error:"):
                self.wrong.append(line)
        close()
        self.tests = len(ended)
        if not ended:
            self.wrong.append("no timing test ran")
        for t in sorted(set(started) - set(ended)):
            self.wrong.append(f"{t} started and never ended")
        if begun != finished:
            self.wrong.append(f"{begun} test processes started and {finished} finished")
        for t in sorted(failed - issues):
            self.wrong.append(f"{t} failed without saying why")
        if status != 0 and not self.missed and not self.wrong:
            self.wrong.append(f"swift test ended with status {status}")


def swift_test(tests):
    """`swift test` on the timing tests, shown as it runs."""
    p = subprocess.Popen(
        ["swift", "test", "--no-parallel", "--filter", tests], cwd=ROOT, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, encoding="utf-8", errors="replace")
    lines = []
    for line in p.stdout:
        sys.stdout.write(line)
        sys.stdout.flush()
        lines.append(line)
    return Run(lines, p.wait())


def words(what, figure):
    return f"{what} {figure[0]:.2f} ms, budget {figure[1]:.2f} ms"


def annotate(level, title, text):
    text = text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print(f"::{level} title={title}::{text}")


def summary(text):
    print(text)
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(path, "a", encoding="utf-8") as f:
            f.write(text + "\n")


def report(run):
    """ci.yml's: a warning for each test that missed a budget."""
    by_test = {}
    for (test, what), figure in run.missed.items():
        by_test.setdefault(test, []).append(words(what, figure))
    for test, misses in by_test.items():
        annotate("warning", "Timing budget missed", f"{test}: " + "; ".join(misses))
    summary(f"Timing: {len(run.missed)} of {len(run.figures)} budgets missed, {run.tests} tests run.")


def enforce(runs):
    """perf.yml's: every figure of every run, and the budgets missed in two or more."""
    keys = list(dict.fromkeys(k for r in runs for k in r.figures))
    table = ["| Test | Measured | " + " | ".join(f"Run {i + 1}" for i in range(len(runs))) + " | Missed |"]
    table.append("| --- | --- |" + " ---: |" * (len(runs) + 1))
    over = []
    for test, what in keys:
        cells = []
        for r in runs:
            f = r.figures.get((test, what))
            miss = (test, what) in r.missed
            cells.append("–" if f is None else f"{f[0]:.2f} / {f[1]:.2f}" + (" ✘" if miss else ""))
        n = sum((test, what) in r.missed for r in runs)
        table.append(f"| {test} | {what} | " + " | ".join(cells) + f" | {n} |")
        if n >= 2:
            over.append(f"{test}: {what} missed its budget in {n} of {len(runs)} runs")
    summary("\n".join(table) + "\n\nMilliseconds: measured / budget. ✘ is a miss.")
    for o in over:
        annotate("error", "Timing budget missed", o)
    summary(f"Timing: {len(over)} of {len(keys)} budgets missed in two or more of {len(runs)} runs.")
    return bool(over)


def main(args):
    if args and (len(args) != 2 or args[0] != "--enforce" or not args[1].isdigit() or int(args[1]) < 2):
        sys.exit(__doc__)
    tests = timed_list()
    runs = [swift_test(tests) for _ in range(int(args[1]) if args else 1)]
    red = enforce(runs) if args else report(runs[0])
    for i, r in enumerate(runs):
        for w in r.wrong:
            annotate("error", "Timing tests broken", f"run {i + 1}: {w}" if args else w)
            red = True
    return 1 if red else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
