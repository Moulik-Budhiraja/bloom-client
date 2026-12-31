#!/usr/bin/env python3
"""Runs tests that are already built in several copies of the app at once.

Nearly all of their time goes by waiting for what the app does after a few seconds, so many of them can wait together.
Usage: run-tests.py DERIVED_DATA TARGET COPIES [--simulators]
       run-tests.py --prepare DERIVED_DATA SIMULATOR
"""
import json, os, re, shutil, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path



def simctl(*words, check=True):
    return subprocess.run(["xcrun", "simctl", *words], check=check, capture_output=True, text=True).stdout.strip()


# The first start of a simulator takes most of a minute of setting up. The others are copies of one that's been through it, and that happens while the tests are built.
if sys.argv[1] == "--prepare":
    file = Path(sys.argv[2]).expanduser() / "simulator"
    file.parent.mkdir(parents=True, exist_ok=True)
    first = simctl("create", "Bloom tests 1", sys.argv[3])
    file.write_text(first)
    simctl("boot", first)
    simctl("bootstatus", first)
    simctl("shutdown", first)
    sys.exit()

data, target, copies = Path(sys.argv[1]).expanduser(), sys.argv[2], int(sys.argv[3])
simulator = len(sys.argv) > 4
kind = "iphonesimulator" if simulator else "macosx"
run = max((data / "Build/Products").glob(f"*{kind}*.xctestrun"), key=lambda file: file.stat().st_mtime)
folder = data / "Logs/Copies"
shutil.rmtree(folder, ignore_errors=True)
folder.mkdir(parents=True)
started = time.time()


def xcodebuild(place, *words, **options):
    return subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", run, "-destination", place,
                           "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never", *words],
                          stderr=subprocess.STDOUT, **options)


def names(place):
    file = folder / "tests.json"
    xcodebuild(place, "-enumerate-tests", "-test-enumeration-style", "flat", "-test-enumeration-format", "json",
               "-test-enumeration-output-path", file, stdout=subprocess.DEVNULL)
    return sorted({test["identifier"] for part in json.loads(file.read_text())["values"] for test in part["enabledTests"]})


def test(number):
    # Neighbours are often alike and take about as long, so each copy gets every so many.
    mine, log = tests[number::copies], folder / f"copy-{number}.log"
    with log.open("w") as output:
        end = xcodebuild(places[number], "-resultBundlePath", folder / f"copy-{number}.xcresult", *(f"-only-testing:{name}" for name in mine),
                         stdout=output, env=os.environ | {"TEST_RUNNER_TEST_COPY": str(number)}).returncode
    text = log.read_text(errors="replace")
    ends = dict(re.findall(r"Test Case '-\[\S+?\.?(\w+ \w+)\]' (passed|failed|skipped)", text))
    print(f"Copy {number + 1}: {len(ends)} of {len(mine)} tests in {time.time() - started:.0f} s", flush=True)
    return end, mine, ends, text


devices = []
try:
    if simulator:
        devices = [(data / "simulator").read_text()]
        for number in range(1, copies): devices.append(simctl("clone", devices[0], f"Bloom tests {number + 1}"))
        # All at once they'd fight over the memory.
        for device in devices:
            simctl("boot", device)
            simctl("bootstatus", device)
            print(f"A simulator is up after {time.time() - started:.0f} s", flush=True)
        places = [f"id={device}" for device in devices]
    else:
        places = ["platform=macOS,arch=arm64"] * copies
    tests = names(places[0])
    print(f"{len(tests)} tests in {copies} copies of the app, ready after {time.time() - started:.0f} s", flush=True)
    with ThreadPoolExecutor(copies) as pool: results = list(pool.map(test, range(copies)))
finally:
    for device in devices:
        simctl("shutdown", device, check=False)
        simctl("delete", device, check=False)

failed, times = not tests, []
for end, mine, ends, text in results:
    missing = [name for name in mine if " ".join(name.rstrip("()").split("/")[-2:]) not in ends]
    for name in missing: print(f"error: {name} didn't run to its end")
    for line in re.findall(r"^.*error: -\[.*$", text, re.M): print(line)
    if end and not missing and "failed" not in ends.values(): print(text[-3000:])
    failed |= bool(end or missing or "failed" in ends.values())
    times += [(float(time), name) for name, time in re.findall(r"Test Case '-\[\S+?\.?(\w+ \w+)\]' \w+ \((\d+\.\d+) seconds", text)]
print("Slowest:", ", ".join(f"{name} {time:.0f} s" for time, name in sorted(times, reverse=True)[:8]))
print(f"{sum(len(ends) for _, _, ends, _ in results)} of {len(tests)} tests ran in {time.time() - started:.0f} s. Logs are in {folder}")
print("** TEST FAILED **" if failed else "** TEST SUCCEEDED **")
sys.exit(failed)
