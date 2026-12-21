"""Sample an already running Preview. No launch, UI interaction or network calls."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import statistics
import subprocess
import time

APP = Path.home() / "Applications/MARU WorkBench Preview.app"
EXE = str(APP / "Contents/MacOS/MaruWorkbench")


def seconds(value):
    fields = value.split(":")
    return sum(float(n) * 60 ** i for i, n in enumerate(reversed(fields)))


def mib(value):
    match = re.fullmatch(r"([0-9.]+)([BKMGT])[+-]?", value)
    if not match:
        raise ValueError("Unexpected top memory unit")
    return float(match[1]) * 1024 ** ("BKMGT".index(match[2]) - 2)


def capture(*args):
    return subprocess.check_output(args, text=True)


def process():
    output = capture("/bin/ps", "-axww", "-o", "pid=,time=,rss=,comm=")
    rows = [line.split(None, 3) for line in output.splitlines()]
    hits = [row for row in rows if len(row) == 4 and row[3] == EXE]
    if len(hits) != 1:
        raise SystemExit("Preview 프로세스 한 개가 실행 중이어야 합니다.")
    pid, cpu, rss, _ = hits[0]
    return pid, seconds(cpu), int(rss) / 1024


def sample():
    pid, cpu, rss = process()
    stamp = time.monotonic()
    lines = capture("/usr/bin/top", "-l", "1", "-pid", pid, "-stats", "pid,mem")
    for line in lines.splitlines():
        fields = line.split()
        if len(fields) == 2 and fields[0] == pid:
            return pid, stamp, cpu, rss, mib(fields[1])
    raise SystemExit("측정 중 프로세스가 종료되었습니다.")


def summarize(samples):
    if len({s[0] for s in samples}) != 1:
        raise ValueError("측정 중 앱이 재시작되었습니다.")
    duration = samples[-1][1] - samples[0][1]
    cpu = 100 * (samples[-1][2] - samples[0][2]) / duration
    peak = max(s[4] for s in samples)
    return dict(samples=len(samples), seconds=round(duration, 2), cpu_percent=round(cpu, 3),
                peak_mem_MiB=peak, mean_rss_MiB=round(statistics.mean(s[3] for s in samples), 1),
                within_budget=0 <= cpu < 1 and peak <= 150)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--samples", type=int, default=11)
    args = parser.parse_args()
    if args.samples < 2:
        parser.error("At least two samples required")
    info = plistlib.loads((APP / "Contents/Info.plist").read_bytes())
    samples = [sample()]
    for _ in range(args.samples - 1):
        time.sleep(2)
        samples.append(sample())
    result = summarize(samples)
    print(json.dumps(dict(installed=info["CFBundleShortVersionString"], **result)))
    raise SystemExit(0 if result["within_budget"] else 1)
