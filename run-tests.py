#!/usr/bin/env python3
"""Runs the Mac's tests, once they're built, in several copies of the app at once.

Nearly all of their time goes by waiting for what the app does after a few seconds, so many of them can wait together.
Usage: run-tests.py DERIVED_DATA [COPIES]
"""
import json, os, re, shutil, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# These measure how fast something is, and need the machine to themselves.
ALONE = ("StartTimeTests",)

data, copies = Path(sys.argv[1]).expanduser(), int((sys.argv + [10])[2])
run = max((data / "Build/Products").glob("*macosx*.xctestrun"), key=lambda file: file.stat().st_mtime)
folder = data / "Logs/Copies"
shutil.rmtree(folder, ignore_errors=True)
folder.mkdir(parents=True)
started = time.time()


def xcodebuild(*words, **options):
    return subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", run, "-destination", "platform=macOS,arch=arm64",
                           "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never", *words],
                          stderr=subprocess.STDOUT, **options)


def test(name, mine):
    log = folder / f"{name}.log"
    with log.open("w") as output:
        end = xcodebuild("-resultBundlePath", folder / f"{name}.xcresult", *(f"-only-testing:{one}" for one in mine),
                         stdout=output, env=os.environ | {"TEST_RUNNER_TEST_COPY": name}).returncode
    text = log.read_text(errors="replace")
    # The app writes to the same place and can cut a line in two, but each test also ends with its time.
    ends = {name: (how, float(time)) for name, how, time in re.findall(r"'-\[\S+?\.?(\w+ \w+)\]' (passed|failed|skipped) \(([\d.]+) seconds", text)}
    print(f"{name}: {len(ends)} of {len(mine)} tests, done after {time.time() - started:.0f} s", flush=True)
    return end, mine, ends, text


file = folder / "tests.json"
xcodebuild("-enumerate-tests", "-test-enumeration-style", "flat", "-test-enumeration-format", "json", "-test-enumeration-output-path", file, stdout=subprocess.DEVNULL)
tests = sorted({one["identifier"] for part in json.loads(file.read_text())["values"] for one in part["enabledTests"]})
alone = [name for name in tests if name.split("/")[-2] in ALONE]
together = [name for name in tests if name not in alone]
print(f"{len(tests)} tests in {copies} copies of the app", flush=True)
# Neighbours are often alike and take about as long, so each copy gets every so many.
with ThreadPoolExecutor(copies) as pool:
    results = list(pool.map(lambda number: test(f"copy{number + 1}", together[number::copies]), range(copies)))
while subprocess.run(["pgrep", "-qf", "xcodebuild archive"]).returncode == 0: time.sleep(1)
results.append(test("alone", alone))

failed, times = not tests, []
for end, mine, ends, text in results:
    missing = [name for name in mine if " ".join(name.removesuffix("()").split("/")[-2:]) not in ends]
    for name in missing: print(f"error: {name} didn't run to its end")
    for line in re.findall(r"^.*error: -\[.*$", text, re.M): print(line)
    bad = [name for name, (how, _) in ends.items() if how == "failed"]
    if end and not missing and not bad: print(text[-3000:])
    failed |= bool(end or missing or bad)
    times += [(time, name) for name, (_, time) in ends.items()]
print("Slowest:", ", ".join(f"{name} {time:.0f} s" for time, name in sorted(times, reverse=True)[:8]))
print(f"{len(times)} of {len(tests)} tests ran in {time.time() - started:.0f} s. Their logs are in {folder}")
print("** TEST FAILED **" if failed else "** TEST SUCCEEDED **")
sys.exit(failed)
