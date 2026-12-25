#!/usr/bin/env python3
"""Runs the tests that read a picture with Vision's accurate recogniser, one at a time (D752).

  scripts/test-vision.py '<swift test filter>' [more `swift test` arguments]

On the CI Mac the recogniser is sometimes down, and sometimes stops partway through a process and
fails every request that process makes after it (OPN-361). Neither is a fault in a change:

  - Each test process asks Vision once first (Tests/VisionProbe). When that fails, its tests are
    skipped.
  - A test that fails with the recogniser's own error runs once more, in a process of its own, and
    that process asks first too. When Vision doesn't answer it, the recogniser is down: that test
    and those still waiting for a second run count as not run. When it answers, the second run
    decides. If the recogniser fails in that one as well, Vision is asked once more: the failure
    stands unless it's down by then.

Tests not run, and tests that needed the second run, are named in a warning and in the job's
summary; the run isn't red for them. Everything else fails the script: a failure that isn't the
recogniser's, in either run, an error from the build, a process that stops before its end, or no
tests at all.
"""
import os
import re
import subprocess
import sys

from vision_down import PROBE_FAILED, SKIPPED, machine_state, own_failures, recogniser_broke, tests

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# The quickest of these tests, run to make a new process ask Vision; its own result isn't used.
ASKS = r"\.ImageVisionTests/recognisesARenderedList\b"

SUITE = re.compile(r"^◇ Suite (\w+) started\.")
STARTED = re.compile(r"^◇ Test (?!run |case )(\S+\(.*?\)) started\.")
ENDED = re.compile(r"^(?:✔|✘|➜) Test (?!run |case )(\S+\(.*?\)) (?:with .*? )?(passed|failed|skipped)\b(.*)")
ISSUE = re.compile(r"^✘ Test (?!run |case )(\S+\(.*?\)) recorded an issue\b(.*)")
RUN_ENDED = re.compile(r"^(?:✔|✘) Test run with \d+ tests?\b")


class Run:
    """What one `swift test` says. A test is named "Suite/test(_:)"."""

    def __init__(self, lines, status):
        self.passed, self.skipped, self.broke = [], [], []
        self.failed = {}  # test: its own failures, the recogniser's left out
        self.wrong = []  # anything wrong with the run itself
        self.why = []  # why the probe failed, for each process where it did
        suite, issues, started, ended = "?", {}, [], []
        begun = finished = 0
        comments = False  # the lines after an issue, while they are its comments
        for line in lines:
            line = line.rstrip("\n")
            if comments and line.startswith("↳"):
                last[-1] += " — " + line[1:].strip()
                continue
            comments = False
            if m := PROBE_FAILED.search(line):
                self.why.append(m[1])
            elif m := SUITE.match(line):
                suite = m[1]
            elif m := ISSUE.match(line):
                last = issues.setdefault(f"{suite}/{m[1]}", [])
                last.append(m[2].strip())
                comments = True
            elif m := STARTED.match(line):
                started.append(f"{suite}/{m[1]}")
            elif m := ENDED.match(line):
                test = f"{suite}/{m[1]}"
                if m[2] == "skipped":
                    if SKIPPED.search(m[3]):
                        self.skipped.append(test)
                    continue
                ended.append(test)
                if m[2] == "passed":
                    self.passed.append(test)
                    continue
                own = own_failures(issues.get(test, []))
                if recogniser_broke(issues.get(test, [])) and not own:
                    self.broke.append(test)
                else:
                    self.failed[test] = own or ["it failed without saying why"]
            elif line.startswith("◇ Test run started"):
                begun += 1
            elif RUN_ENDED.match(line):
                finished += 1
            elif line.startswith("error:"):
                self.wrong.append(line)
        for t in sorted(set(started) - set(ended)):
            self.wrong.append(f"{t} started and never ended")
        if begun != finished:
            self.wrong.append(f"{begun} test processes started and {finished} finished")
        if not ended and not self.skipped:
            self.wrong.append("no Vision test ran")
        if status != 0 and not (self.broke or self.failed or self.wrong):
            self.wrong.append(f"swift test ended with status {status}")


def swift_test(chosen, *more):
    """`swift test` on the tests `chosen` matches, shown as it runs."""
    args = ["swift", "test", "--no-parallel", "--filter", chosen, *more]
    print("test-vision:", " ".join(args), flush=True)
    p = subprocess.Popen(
        args, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, encoding="utf-8", errors="replace")
    lines = []
    for line in p.stdout:
        sys.stdout.write(line)
        sys.stdout.flush()
        lines.append(line)
    return Run(lines, p.wait())


def annotate(level, title, text):
    text = text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print(f"::{level} title={title}::{text}")


def main(args):
    if not args:
        sys.exit(__doc__)
    more = args[1:]
    machine_state(failed=False)
    first = swift_test(args[0], *more)
    failed, wrong, why = dict(first.failed), list(first.wrong), list(first.why)
    not_run, second = list(first.skipped), []
    if first.broke or first.why:
        machine_state(failed=True)

    if "--skip-build" not in more:
        more = [*more, "--skip-build"]
    waiting = list(first.broke)
    while waiting:
        test = waiting[0]
        again = swift_test(r"\." + test.split("(")[0] + r"\b", *more)
        wrong += again.wrong
        if test in again.broke:
            asked = swift_test(ASKS, *more)
            why += asked.why
            if not asked.why:
                failed[test] = ["the recogniser failed in two processes, and answered a new one after each"]
        why += again.why
        if test in again.failed:
            failed[test] = [f"on its second run: {i}" for i in again.failed[test]]
        elif test in again.passed:
            second.append(test)
        elif test not in failed:
            # Down now. (Or it never ended, which `wrong` has.)
            not_run += waiting
            break
        waiting.pop(0)

    ran = len(first.passed) + len(second) + len(failed)
    text = ["### Vision tests", "", f"{tests(ran)} ran to a result, {len(failed)} failed, {len(not_run)} not run.", ""]
    if not_run:
        reason = "; ".join(dict.fromkeys(why)) or "see the log"
        said = f"{tests(len(not_run))} skipped: Vision's accurate recogniser isn't working on this Mac"
        annotate("warning", "Vision tests skipped", f"{said} ({reason}). Not run: {', '.join(not_run)}")
        text += [f"{said} ({reason}). Not run:", ""] + [f"- {t}" for t in not_run] + [""]
    if second:
        said = (
            "Vision's accurate recogniser stopped partway through a test process. "
            f"{tests(len(second))} passed on a second run, in a process of its own")
        annotate("warning", "Vision tests run twice", f"{said}: {', '.join(second)}")
        text += [f"{said}:", ""] + [f"- {t}" for t in second] + [""]
    for test, issues in failed.items():
        annotate("error", "Vision test failed", f"{test}: {'; '.join(issues)}")
        text += [f"- ✘ {test}: {issues[0]}"]
    for w in wrong:
        annotate("error", "Vision tests broken", w)
        text += [f"- ✘ {w}"]
    print("\n".join(text))
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(path, "a", encoding="utf-8") as f:
            f.write("\n".join(text) + "\n")
    return 1 if failed or wrong else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
