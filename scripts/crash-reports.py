#!/usr/bin/env python3
"""After a failed CI job: what macOS recorded about test processes that died during it (OPN-346).

A test process that crashes or is killed for memory ends with no summary line and no recorded
issue; `swift test` only names the target. macOS knows why, but not for long on the CI Mac: the
crash reports leave ~/Library/Logs/DiagnosticReports within days, and the kernel's and the crash
reporter's lines leave the unified log within a day or three. So this reads them while the job
is still running:

- crash reports (.ips, bug type 309) of test processes written since the job started: exception,
  the faulting thread's top frames and its queue (a cooperative-pool thread means Swift
  concurrency's 512 KB stacks, OPN-339), and any message the runtime left (fatalError);
- jetsam reports (bug type 298) since the job started: whether a test process was killed for
  memory, and why;
- the unified log's lines on those deaths, which survive even when macOS skips writing a report
  for a repeated identical crash.

It prints only lines about test processes, with the home folder shown as ~; other processes are
counted, never named. Full copies go to a folder on the runner (--keep), never to the job's
artifacts: the repository is public and the reports describe the whole machine.
"""

import argparse
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import time
from datetime import datetime

# Processes that run tests: SwiftPM's helper and XCTest's runner, and the binaries the tests launch.
TEST_PROCESSES = ("swiftpm-testing-helper", "xctest", "nexus", "OpenNexus")
# The kernel truncates process names in its log lines.
LOG_NAMES = ("swiftpm-testing", "xctest", "nexus", "OpenNexus")
HOME = os.path.expanduser("~")
REPORT_DIRS = [
    os.path.join(HOME, "Library/Logs/DiagnosticReports"),
    os.path.join(HOME, "Library/Logs/DiagnosticReports/Retired"),
    "/Library/Logs/DiagnosticReports",
    "/Library/Logs/DiagnosticReports/Retired",
]
FRAMES = 20


def private(text):
    """The home folder as ~, and any other user's name out of a path."""
    text = text.replace(HOME, "~")
    return re.sub(r"/Users/[^/\s]+", "/Users/…", text)


def error_text(e):
    """What went wrong, without the file it went wrong on: an OSError's text names its path,
    and a report's file name names its app."""
    if isinstance(e, OSError):
        return f"{type(e).__name__}: {e.strerror or e.errno}"
    if isinstance(e, json.JSONDecodeError):
        return f"{type(e).__name__}: {e.msg}, line {e.lineno} column {e.colno}"
    if isinstance(e, subprocess.TimeoutExpired):
        return f"{type(e).__name__}: no answer after {e.timeout:.0f} s"
    return type(e).__name__


def is_test_process(name):
    return any(name == p or name.startswith(p + "-") for p in TEST_PROCESSES)


def read_report(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        head = json.loads(f.readline())
        rest = f.read()
    try:
        body = json.loads(rest)
    except json.JSONDecodeError:
        body = {}
    return head, body


def reports_since(since):
    """New reports, waiting for the crash reporter to finish one still being written.

    It takes seconds to write one (6 s for a small process here), and the step that failed can
    end moments after its process died, so this looks again until 10 s have passed."""
    first = time.time()
    deadline = first + 40
    while True:
        found, writing = {}, False
        for d in REPORT_DIRS:
            for p in glob.glob(os.path.join(d, "*.ips")) + glob.glob(os.path.join(d, ".*.ips")):
                try:
                    mtime = os.path.getmtime(p)
                except OSError:
                    continue
                if mtime < since:
                    continue
                if os.path.basename(p).startswith("."):
                    writing = True
                else:
                    found[p] = mtime
        if (not writing and time.time() - first >= 10) or time.time() > deadline:
            # The times read above: a report can move to Retired or go before a second look.
            return sorted(found, key=found.get)
        time.sleep(2)


def describe_crash(path, body):
    out = [f"Crash report {os.path.basename(path)}"]
    out.append(f"  process: {body.get('procName')} [{body.get('pid')}], {body.get('captureTime', '')}")
    exc = body.get("exception", {})
    if exc:
        out.append(
            "  exception: "
            + ", ".join(str(exc[k]) for k in ("type", "signal", "subtype", "codes") if exc.get(k))
        )
    term = body.get("termination", {})
    if term:
        out.append(f"  termination: {term.get('namespace', '')} {term.get('indicator', '')}".rstrip())
    region = body.get("vmRegionInfo", "")
    if region:
        lines = [line.strip() for line in region.splitlines() if line.strip()]
        out.append("  memory region: " + " | ".join(lines[:4]))
        if "stack guard" in region.lower():
            out.append("  -> the address is in a thread's stack guard: a stack overflow")
    for image, messages in (body.get("asi") or {}).items():
        for m in messages if isinstance(messages, list) else [messages]:
            out.append(f"  message ({image}): {str(m).strip()}")
    images = body.get("usedImages", [])
    threads = body.get("threads", [])
    i = body.get("faultingThread")
    if isinstance(i, int) and 0 <= i < len(threads):
        t = threads[i]
        where = ", ".join(x for x in (t.get("name"), t.get("queue")) if x)
        out.append(f"  faulting thread {i}" + (f" ({where})" if where else "") + ":")
        frames = t.get("frames", [])
        for n, fr in enumerate(frames[:FRAMES]):
            idx = fr.get("imageIndex")
            image = images[idx].get("name", "?") if isinstance(idx, int) and idx < len(images) else "?"
            symbol = fr.get("symbol") or f"+{fr.get('imageOffset', '?')}"
            src = f"  {fr['sourceFile']}:{fr.get('sourceLine', '')}" if fr.get("sourceFile") else ""
            out.append(f"    {n:2} {image:<28} {symbol}{src}")
        if len(frames) > FRAMES:
            out.append(f"    … {len(frames) - FRAMES} more frames")
    return out


def describe_jetsam(path, body):
    page = body.get("memoryStatus", {}).get("pageSize") or 16384
    procs = body.get("processes", [])
    killed = [p for p in procs if p.get("reason")]
    ours = [p for p in killed if is_test_process(p.get("name", ""))]
    out = [f"Jetsam report {os.path.basename(path)} ({body.get('date', '')})"]
    for p in ours:
        mb = p.get("rpages", 0) * page / 1_048_576
        out.append(f"  KILLED {p.get('name')} [{p.get('pid')}]: {p.get('reason')}, {mb:.0f} MB resident")
    if len(killed) > len(ours):
        out.append(f"  {len(killed) - len(ours)} other process(es) killed (not named here)")
    running = [p for p in procs if is_test_process(p.get("name", "")) and not p.get("reason")]
    for p in running:
        mb = p.get("rpages", 0) * page / 1_048_576
        out.append(f"  running, not killed: {p.get('name')} [{p.get('pid')}], {mb:.0f} MB resident")
    if is_test_process(body.get("largestProcess", "")):
        out.append(f"  the largest process was {body['largestProcess']}")
    return out, bool(ours)


def unified_log(since_text, keep):
    predicate = (
        '(process == "kernel" AND (eventMessage CONTAINS[c] "memorystatus" OR eventMessage CONTAINS[c] "jetsam"'
        ' OR eventMessage CONTAINS "swiftpm-testing" OR eventMessage CONTAINS "xctest"))'
        ' OR (process == "osanalyticshelper" AND eventMessage CONTAINS "creating type")'
        ' OR (process == "ReportCrash" AND (eventMessage CONTAINS "swiftpm-testing" OR eventMessage CONTAINS "xctest"))'
    )
    try:
        r = subprocess.run(
            ["/usr/bin/log", "show", "--start", since_text, "--style", "compact", "--predicate", predicate],
            capture_output=True, text=True, timeout=600,
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        return [f"  (log show failed: {error_text(e)})"]
    if r.returncode != 0:
        err = " ".join(r.stderr.split())[:300]
        return [f"  (log show failed, exit {r.returncode}: {private(err) or 'no message'})"]
    if keep:
        with open(os.path.join(keep, "unified-log.txt"), "w") as f:
            f.write(r.stdout)
    lines = [
        private(line)
        for line in r.stdout.splitlines()
        if re.match(r"\d{4}-\d\d-\d\d ", line)
        and (any(n in line for n in LOG_NAMES) or ("JetsamEvent" in line and "creating type" in line))
    ]
    return lines or ["  (none)"]


def prune(parent, keep_last):
    runs = sorted(
        (os.path.join(parent, d) for d in os.listdir(parent) if os.path.isdir(os.path.join(parent, d))),
        key=os.path.getmtime,
    )
    for d in runs[:-keep_last]:
        shutil.rmtree(d, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--since", required=True, help="local time the job started, YYYY-MM-DD HH:MM:SS")
    ap.add_argument("--keep", help="folder on this Mac for full copies, one subfolder per run")
    ap.add_argument("--run", default=os.environ.get("GITHUB_RUN_ID", "local"), help="subfolder name")
    args = ap.parse_args()
    since = datetime.strptime(args.since, "%Y-%m-%d %H:%M:%S").timestamp()

    keep = None
    if args.keep:
        parent = os.path.expanduser(args.keep)
        keep = os.path.join(parent, args.run)
        os.makedirs(keep, exist_ok=True)

    crashes = jetsams = 0
    print(f"Reports written since {args.since}:")
    for path in reports_since(since):
        try:
            head, body = read_report(path)
        except (OSError, ValueError) as e:
            # Not named: until it is read, the report could be any app's.
            print(f"  a report could not be read ({error_text(e)})")
            continue
        bug = str(head.get("bug_type") or body.get("bug_type"))
        if bug == "309" and is_test_process(body.get("procName", "")):
            crashes += 1
            print("\n".join(private(line) for line in describe_crash(path, body)))
        elif bug == "298":
            lines, ours = describe_jetsam(path, body)
            jetsams += ours
            print("\n".join(private(line) for line in lines))
        else:
            continue
        if keep:
            shutil.copy2(path, keep)
    if crashes == 0 and jetsams == 0:
        print("  no crash or jetsam report for a test process")

    print("\nThe unified log on test processes, crash reports and jetsam since then:")
    for line in unified_log(args.since, keep):
        print(line)

    if keep:
        prune(os.path.dirname(keep), 30)
        print(f"\nFull copies on the runner: {private(keep)}")


if __name__ == "__main__":
    sys.exit(main())
