"""What scripts/test-vision.py and scripts/test-ios.py share: telling Vision's accurate recogniser
failing (D752) from a test failing, and what the Mac was doing at the time."""
import re
import subprocess

# The recogniser's own failure, as Tests/VisionProbe and the import's error say it.
BROKE = re.compile(r"Vision's accurate recogniser failed|CRImageReaderError|text recognition failed")
SKIPPED = re.compile(r"Vision's accurate recogniser isn't working on this Mac")
PROBE_FAILED = re.compile(r"VISION-PROBE failed: (.+?)(?: after [\d.]+ s)?\s*$")
# A test case's arguments, in "recorded an issue with 1 argument structure → … at File.swift:1:2".
CASE = re.compile(r"^\s*with \d+ arguments? (.*?)(?: at \S+?:\d+:\d+: |: (?:Expectation failed|Caught error|Issue recorded))")


def own_failures(issues):
    """Of one test's issues, in order, those that aren't the recogniser's: each case's up to the
    recogniser's first failure in it. What a case says after that says nothing about the change."""
    broken, own = set(), []
    for text in issues:
        found = CASE.match(text)
        case = found[1] if found else ""
        if BROKE.search(text):
            broken.add(case)
        elif case not in broken:
            own.append(text)
    return own


def recogniser_broke(issues):
    return any(BROKE.search(i) for i in issues)


def tests(n):
    return f"{n} test" if n == 1 else f"{n} tests"


def machine_state(failed):
    """The Mac's load, memory, disk and heat, for finding why the recogniser fails (OPN-361). Once it
    has `failed`, the Neural Engine's errors too, where the recogniser's model is compiled. Only the
    system's own model services and the test process: this repository's logs are public."""
    print("::group::The Mac " + ("as Vision's recogniser failed" if failed else "before the Vision tests"))
    commands = [
        ["uptime"], ["memory_pressure", "-Q"], ["sysctl", "vm.swapusage"], ["df", "-h", "/"], ["pmset", "-g", "therm"],
    ]
    if failed:
        commands.append([
            "log", "show", "--last", "3m", "--style", "compact", "--predicate",
            '(process == "aned" OR process == "ANECompilerService" OR process == "swiftpm-testing-helper")'
            ' AND (messageType == error OR messageType == fault) AND NOT (subsystem BEGINSWITH "com.apple.appintents")',
        ])
    for args in commands:
        try:
            text = subprocess.run(
                args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, encoding="utf-8", errors="replace",
                timeout=30).stdout
        except (subprocess.SubprocessError, OSError) as e:
            text = f"{e}\n"
        lines = [line[:400] for line in text.splitlines()]
        print("$ " + " ".join(args[:4]))
        print("\n".join(lines[:5] + ["…"] + lines[-35:] if len(lines) > 40 else lines))
    print("::endgroup::", flush=True)
