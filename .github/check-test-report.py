"""Run the Mac test driver with interleaved console output and a separate result bundle."""
import json
import runpy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

DRIVER = Path(__file__).resolve().parents[1] / "run-tests.py"


class TestReport(unittest.TestCase):
    def check(self, result, failure, exit_code=0):
        def run(args, **kwargs):
            if args[0] == "pgrep":
                return subprocess.CompletedProcess(args, 1)
            if "-enumerate-tests" in args:
                names = ["BloomTests/SeerrTests/testStarted()", "BloomTests/StartTimeTests/testTime()"]
                args[-1].write_text(json.dumps({"values": [{"enabledTests": [{"identifier": name} for name in names]}]}))
            elif args[0] == "xcodebuild":
                print("Test Case '-[BloomTests.SeerrTests testSta[connection] socket error\nrted]' passed (0.003 seconds).",
                      file=kwargs["stdout"])
                return subprocess.CompletedProcess(args, exit_code)
            else:
                self.assertEqual(args[:4], ["xcrun", "xcresulttool", "get", "test-results"])
                alone = args[args.index("--path") + 1].stem == "alone"
                case = {"nodeType": "Test Case", "nodeIdentifier": "StartTimeTests/testTime()" if alone else "SeerrTests/testStarted()",
                        "result": "Passed" if alone else result, "durationInSeconds": 0.003}
                nodes = [{"nodeType": "Test Suite", "children": [case] if alone or result else []}]
                return subprocess.CompletedProcess(args, 0, json.dumps({"testNodes": nodes}))
            return subprocess.CompletedProcess(args, 0)

        with tempfile.TemporaryDirectory() as data:
            products = Path(data) / "Build/Products"
            products.mkdir(parents=True)
            (products / "test-macosx.xctestrun").touch()
            with patch.object(sys, "argv", [str(DRIVER), data, "1"]), patch.object(subprocess, "run", run), \
                    patch("builtins.print"), self.assertRaises(SystemExit) as end:
                runpy.run_path(str(DRIVER))
            self.assertEqual(end.exception.code, failure)

    def test_split_console_line(self):
        self.check("Passed", False)
        self.check("Skipped", False)

    def test_failure_or_missing_result(self):
        self.check("Failed", True)
        self.check(None, True)
        self.check("Passed", True, exit_code=65)


if __name__ == "__main__":
    unittest.main()
