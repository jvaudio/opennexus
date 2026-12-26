#!/usr/bin/env python3
"""Runs the iPad and iPhone app's hosted tests in the simulator, within a time budget (OPN-290).

  scripts/test-ios.py        after `xcodebuild … -derivedDataPath .build/ipad-dd build-for-testing`

OPENNEXUS_IPAD_DD names another build folder, as ios-build.yml does for next/0.5 (D918).

What runs: every suite in App/iOS/Tests (target OpenNexusiOSTests), one at a time in the app.
What doesn't, by name:
  - OpenNexusiOSUITests (App/iOS/UITests). These drive the app from outside, need Automation
    permission (OPN-82), and take over 12 minutes: testSettingsAudit alone took 654 s in run
    46753677935. They would run here with that permission and a budget of their own.
  - LiveTests. They take turns with a Mac, MinIO and the relay: scripts/test-ipad.sh runs them.

A test that shows no progress for STALL seconds is stopped, not waited for. The app's stack, its
log and a picture of the screen are kept in .build/ios-tests, and the suites that hadn't run yet
run without it, so one stall can't hide the others. A crash is treated the same way. The whole
script ends within BUDGET seconds whatever happens.

Three tests read a picture with Vision's accurate recogniser, which is sometimes down on the CI
Mac (D752). They are skipped when the app's first question to it fails, and one that fails with
the recogniser's own error runs once more in a new launch of the app, by the same rules as the
Mac's in scripts/test-vision.py.

As in ci.yml, a timing budget missed is a warning on the run (D754). Anything else that fails,
a suite that never ran included, fails the script.
"""
import glob
import json
import os
import queue
import re
import shutil
import signal
import subprocess
import sys
import threading
import time

from vision_down import PROBE_FAILED, SKIPPED, own_failures, recogniser_broke, tests

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, ".build/ios-tests")
DERIVED = os.environ.get("OPENNEXUS_IPAD_DD") or ".build/ipad-dd"
TARGET = "OpenNexusiOSTests"
APP = "com.opennexus.OpenNexus"
# A simulator of CI's own: the app is removed from it before each run, so no map or Inbox idea
# is left from the last one, and the maintainer's simulators keep theirs.
DEVICE = "OpenNexus CI iPad"
MODEL = os.environ.get("OPENNEXUS_IPAD_DEVICE") or "iPad Pro 13-inch (M5)"

BUDGET = 360  # everything, the simulator's start included
STALL = 60  # without a test starting or ending; the slowest took 15 s in run 46753677935
LAUNCH = 120  # from xcodebuild's start to the first test

NOT_HERE = {"LiveTests"}
# The expectations that are timing budgets: the test, and what its message says.
BUDGETS = {
    "keyToCaretUnder16ms()": r"key→caret median",
    "reflow1000NodesUnder50ms()": r"1k reflow median",
    "panAndZoom5000NodesAt120fps()": r"(pan|zoom) [\d.]+ ms",
    "warmRenderIsFast()": r"median.*< 5",
}

# A quick test that needs Vision, run to make a new app ask it.
ASKS = ("GoldenTests", "exportsAndSlidesAreUpright()")

SUITE = re.compile(r"[◇✔✘➜] Suite (\w+) (started|passed|failed|skipped)\b")
STARTED = re.compile(r"◇ Test (?!run |case )(\w+\(.*?\)) started\.")
ENDED = re.compile(r"[✔✘➜] Test (?!run |case )(\w+\(.*?\)) (?:with .*? )?(passed|failed|skipped)\b(?: after ([\d.]+) seconds)?")
ISSUE = re.compile(r"✘ Test (?!run |case )(\w+\(.*?\)) recorded an issue\b(.*)")
CASE = re.compile(r"◇ Test case .* started\.")


def out_of_time(*_):
    raise SystemExit("test-ios: stopped from outside")


def command(*args, seconds=30, check=False):
    """A command's output; an empty string if it fails or takes too long, unless `check`."""
    try:
        return subprocess.run(
            args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, encoding="utf-8", errors="replace",
            timeout=seconds, check=check).stdout
    except (subprocess.SubprocessError, OSError) as e:
        if check:
            sys.exit(f"test-ios: {' '.join(args)}: {e}\n{getattr(e, 'output', '') or ''}")
        return ""


def simulator():
    """CI's simulator, made the first time: its id, and whether it was running already."""
    found = json.loads(command("xcrun", "simctl", "list", "devices", "available", "-j", check=True))
    for devices in found["devices"].values():
        for d in devices:
            if d["name"] == DEVICE:
                return d["udid"], d["state"] == "Booted"
    made = command("xcrun", "simctl", "create", DEVICE, MODEL, check=True).split()
    print(f"test-ios: made the simulator “{DEVICE}” ({MODEL})")
    return made[-1], False


def suites_in_source():
    names = set()
    for path in glob.glob(os.path.join(ROOT, "App/iOS/Tests/*.swift")):
        names.update(re.findall(r"^\s*@Suite.*\bstruct (\w+Tests)\b", open(path, encoding="utf-8").read(), re.M))
        names.update(re.findall(r"^struct (\w+Tests)\b", open(path, encoding="utf-8").read(), re.M))
    return names - {"HostedTests"} - NOT_HERE


class Results:
    def __init__(self):
        self.tests = {}  # (suite, test): [result, seconds]
        self.issues = {}  # (suite, test): [message]
        self.done = set()  # suites that ran to their end
        self.suite = "?"
        self.running = None  # the test that has started and not ended
        self.stopped = {}  # (suite, test): how it stopped a run, whatever a later run says
        self.last = None  # the issue whose comment may follow
        self.down = []  # tests skipped because Vision's recogniser is down
        self.why = []  # what it said

    def read(self, line):
        """Takes one line in; true if it shows progress."""
        if m := PROBE_FAILED.search(line):
            self.why.append(m[1])
            return False
        if m := SUITE.search(line):
            self.last = None
            if m[2] == "started":
                self.suite = m[1]
            elif m[2] != "skipped":
                self.done.add(m[1])
            return True
        if m := ISSUE.search(line):
            self.last = self.issues.setdefault((self.suite, m[1]), [])
            self.last.append(m[2].strip())
            return False
        if self.last and (m := re.search(r"↳ (.*)", line)):
            self.last[-1] += " — " + m[1]
            return False
        if m := STARTED.search(line):
            self.last = None
            self.running = (self.suite, m[1])
            self.tests[self.running] = ["running", None]
            return True
        if m := ENDED.search(line):
            self.last = None
            if SKIPPED.search(line):
                self.down.append((self.suite, m[1]))
            if m[2] != "skipped":
                self.tests[self.suite, m[1]] = [m[2], float(m[3]) if m[3] else None]
            self.running = None
            return True
        return bool(CASE.search(line))


def evidence(device, name):
    """What the app was doing when it stopped answering."""
    place = os.path.join(OUT, re.sub(r"\W+", "-", name).strip("-"))
    command("xcrun", "simctl", "io", device, "screenshot", place + ".png", seconds=15)
    # A simulator's processes are the Mac's own; the path tells this device's from another's.
    for pid in command("pgrep", "-f", f"{device}/.*/OpenNexus.app/OpenNexus").split():
        command("sample", pid, "3", "-file", f"{place}-{pid}.sample.txt", seconds=20)
        if os.path.exists(f"{place}-{pid}.sample.txt"):
            text = open(f"{place}-{pid}.sample.txt", encoding="utf-8", errors="replace").read()
            print(f"--- sample of {pid}, its start ---\n" + "\n".join(text.splitlines()[:120]))
    log = command(
        "xcrun", "simctl", "spawn", device, "log", "show", "--last", "2m", "--style", "compact", "--predicate",
        'process == "OpenNexus" OR process == "SpringBoard"', seconds=30)
    with open(place + ".log", "w", encoding="utf-8") as f:
        f.write(log)
    print("--- the simulator's log, its end ---\n" + "\n".join(log.splitlines()[-40:]))


def stop(process):
    for s in (signal.SIGINT, signal.SIGKILL):
        try:
            os.killpg(process.pid, s)
            process.wait(10)
            return
        except subprocess.TimeoutExpired:
            continue
        except ProcessLookupError:
            return


def run(device, results, skipped, number, end, only=TARGET):
    """One `xcodebuild` run. Its exit status, or why it was stopped."""
    args = [
        "xcodebuild", "-project", "App/OpenNexusiOS.xcodeproj", "-scheme", "OpenNexus iOS",
        "-destination", f"platform=iOS Simulator,id={device}", "-derivedDataPath", DERIVED,
        "-resultBundlePath", os.path.join(OUT, f"hosted-{number}.xcresult"),
        "-parallel-testing-enabled", "NO",
        # After a failure xcodebuild otherwise gathers a sysdiagnose, for minutes, saying nothing.
        "-collect-test-diagnostics", "never",
        f"-only-testing:{only}",
    ] + [f"-skip-testing:{TARGET}/{s}" for s in skipped] + ["test-without-building"]
    print("test-ios:", " ".join(args), flush=True)
    process = subprocess.Popen(
        args, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        encoding="utf-8", errors="replace", start_new_session=True)
    lines = queue.Queue()

    def pump():
        for line in process.stdout:
            lines.put(line)
        lines.put(None)

    threading.Thread(target=pump, daemon=True).start()
    limit = time.monotonic() + LAUNCH
    try:
        while True:
            wait = min(limit, end) - time.monotonic()
            try:
                line = lines.get(timeout=max(wait, 0.01))
            except queue.Empty:
                line = ""
            if line is None:
                return process.wait(10)
            if line:
                # The app logs this three times for every map it lays out.
                if "Failed to get or decode unavailable reasons" not in line:
                    sys.stdout.write(line)
                    sys.stdout.flush()
                if results.read(line):
                    limit = time.monotonic() + STALL
            if time.monotonic() > min(limit, end):
                over = time.monotonic() > end
                why = "the whole run's time was up" if over else "no progress"
                name = results.running[1] if results.running else "between-tests"
                print(f"test-ios: stopping at {name}: {why}", flush=True)
                evidence(device, name)
                return why
    finally:
        if process.poll() is None:
            stop(process)


def annotate(level, title, text):
    text = text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print(f"::{level} title={title}::{text}")


def broke(results):
    """The tests that failed only because Vision's recogniser did."""
    return [
        key for key, (result, _) in results.tests.items()
        if result == "failed" and key not in results.stopped and recogniser_broke(results.issues.get(key, []))
        and not own_failures(results.issues[key])
    ]


def second_runs(device, results, end):
    """Runs each test the recogniser failed in once more, in an app of its own (D752). Returns the
    tests that passed then; those not run go to `results.down`. The rest keep a failure."""
    waiting, passed, number = broke(results), [], 10

    def launch(test):
        nonlocal number
        number += 1
        command("xcrun", "simctl", "terminate", device, APP)
        said = Results()
        run(device, said, [], number, end, only=f"{TARGET}/HostedTests/{'/'.join(test)}")
        results.why += said.why
        return said

    while waiting and time.monotonic() < end:
        key = waiting[0]
        again = launch(key)
        # Failed by the recogniser again: a new app asks Vision once more, whatever its test does.
        if again.down or (broke(again) and launch(ASKS).down):
            for k in waiting:
                del results.tests[k]
            results.down += waiting
            break
        if key in again.tests:
            results.tests[key] = again.tests[key]
            results.issues[key] = again.issues.get(key, [])
            if again.tests[key][0] == "passed":
                passed.append(key)
        waiting.pop(0)
    return passed


def report(results, wrong, seconds, second):
    rows, misses = [], 0
    for key, (result, took) in results.tests.items():
        issues = results.issues.get(key, [])
        result = results.stopped.get(key, result)
        real = [i for i in issues if not (key[1] in BUDGETS and re.search(BUDGETS[key[1]], i))]
        name = f"{key[0]}/{key[1]}"
        if result == "failed" and issues and not real:
            result = "budget missed"
            misses += 1
            annotate("warning", "Timing budget missed", f"{name}: " + "; ".join(issues))
        elif result != "passed":
            result = "never ended" if result == "running" else result
            wrong.append(f"{name} {result}: " + ("; ".join(real) or "no message"))
        rows.append((name, result, took))
    passed = sum(r[1] == "passed" for r in rows)
    vision = []
    results.down = list(dict.fromkeys(results.down))
    if results.down:
        why = "; ".join(dict.fromkeys(results.why)) or "see the log"
        vision.append(
            f"{tests(len(results.down))} skipped: Vision's accurate recogniser isn't working on this Mac ({why}). "
            f"Not run: {', '.join('/'.join(k) for k in results.down)}")
        annotate("warning", "Vision tests skipped", vision[-1])
    if second:
        vision.append(
            f"Vision's accurate recogniser stopped partway through a run. {tests(len(second))} passed on a second "
            f"run, in an app of its own: {', '.join('/'.join(k) for k in second)}")
        annotate("warning", "Vision tests run twice", vision[-1])
    text = [
        "### iPad and iPhone hosted tests", "",
        f"{passed} of {len(rows)} passed, {misses} timing budgets missed, {seconds:.0f} s in all.", "",
    ] + [f"- {v}" for v in vision] + [f"- ✘ {w}" for w in wrong] + ["", "| Test | Result | Seconds |", "| --- | --- | ---: |"]
    text += [f"| {n} | {r} | {'–' if t is None else f'{t:.2f}'} |" for n, r, t in rows]
    print("\n".join(text))
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(path, "a", encoding="utf-8") as f:
            f.write("\n".join(text) + "\n")
    for w in wrong:
        annotate("error", "iPad and iPhone hosted tests", w)


def main():
    signal.signal(signal.SIGTERM, out_of_time)
    begun = time.monotonic()
    end = begun + BUDGET
    shutil.rmtree(OUT, ignore_errors=True)
    os.makedirs(OUT)
    results, wrong, skipped, second = Results(), [], [], []
    device, was_running = simulator()
    try:
        command("xcrun", "simctl", "bootstatus", device, "-b", seconds=180, check=True)
        command("xcrun", "simctl", "uninstall", device, APP)
        print(f"test-ios: the simulator was ready after {time.monotonic() - begun:.0f} s")
        for number in range(1, 6):
            status = run(device, results, skipped, number, end)
            stuck = results.running
            if stuck is None:
                # Budget misses fail xcodebuild too, so its status counts only when no test says why.
                failed = any(r[0] != "passed" for r in results.tests.values())
                if isinstance(status, str):
                    wrong.append(f"stopped between tests: {status}")
                elif status != 0 and not failed:
                    wrong.append(f"xcodebuild ended with status {status}")
                break
            results.stopped[stuck] = "stalled" if isinstance(status, str) else "crashed the app"
            results.running = None
            if time.monotonic() > end:
                break
            # Again, with neither what stopped it nor the suites that have finished.
            skipped = [s for s in skipped if s.count("/") == 2]
            skipped.append(f"HostedTests/{stuck[0]}/{stuck[1]}")
            skipped += [f"HostedTests/{s}" for s in sorted(results.done - {"HostedTests"})]
            command("xcrun", "simctl", "terminate", device, APP)
        for s in sorted(suites_in_source() - results.done):
            wrong.append(f"{s} didn't run to its end")
        second = second_runs(device, results, end)
    finally:
        if not was_running:
            command("xcrun", "simctl", "shutdown", device, seconds=60)
    report(results, wrong, time.monotonic() - begun, second)
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
