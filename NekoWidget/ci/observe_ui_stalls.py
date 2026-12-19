"""Capture a blocked UI thread before XCTest terminates its synthetic app."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import re
import sys

from quick_launch_diagnostics import app_processes, command, sample_frames

CASE = re.compile(rb"Test Case '-\[NekoWidgetUITests\.(\w+) (test\w+)\]' (started|passed|failed|skipped)")
STALL = b"App event loop idle notification not received"


def capture(device, output, case, number):
    raw, status = command(["ps", "-axo", "pid=,stat=,comm="])
    apps = app_processes(raw, device) if raw else []
    frames = []
    if len(apps) == 1:
        # The first symbol lookup on a hosted runner can outlast the sampling
        # interval. Do not extend XCTest's own deadline or delay log output.
        trace, status = command(["sample", str(apps[0]["pid"]), "1", "10", "-file", "/dev/stdout"], timeout=50)
        if trace:
            frames = sample_frames(trace)
    elif raw is not None:
        status = "no-unique-app"
    report = {"test": case, "status": status, "frames": frames}
    (output / f"ui-stall-{number}.json").write_text(json.dumps(report, indent=2), encoding="utf8")


def observe(lines, submit):
    case = None
    count = 0
    for line in lines:
        match = CASE.search(line)
        if match:
            case = "/".join(x.decode("ascii") for x in match.groups()[:2]) if match[3] == b"started" else None
        if case and STALL in line and count < 5:
            count += 1
            submit(case, count)
            case = None


if __name__ == "__main__":
    device, output = sys.argv[1:]
    # Never block the XCTest log stream on a sample, or store raw logs here.
    with ThreadPoolExecutor(max_workers=1) as pool:
        observe(sys.stdin.buffer, lambda case, number: pool.submit(capture, device, Path(output), case, number))
