import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import observe_ui_stalls as stalls

DEVICE = "00000000-AAAA-BBBB-CCCC-123456789ABC"
APP = "/data/Containers/Bundle/Application/" + DEVICE + "/NekoWidget.app/NekoWidget"
ROW = "123 S /users/runner/CoreSimulator/Devices/" + DEVICE + APP


class UIStallTests(unittest.TestCase):
    def test_stalls_match_only_the_running_ui_case(self):
        lines = [stalls.STALL, b"Test Case '-[NekoWidgetUITests.A testOne]' started.",
                 stalls.STALL, stalls.STALL, b"Test Case '-[NekoWidgetUITests.A testTwo]' started.",
                 b"Test Case '-[NekoWidgetUITests.A testTwo]' passed (0.5 seconds).", stalls.STALL,
                 b"Test Case '-[NekoWidgetUITests.B testThree]' started.", stalls.STALL]
        reports = []
        stalls.observe(io.BytesIO(b"\n".join(lines)), lambda *data: reports.append(data))
        self.assertEqual(reports, [("A/testOne", 1), ("B/testThree", 2)])

    def test_unrelated_simulator_never_sampled(self):
        with tempfile.TemporaryDirectory() as temp, patch.object(stalls, "command", return_value=(ROW, "ok")) as run:
            stalls.capture("another-device", Path(temp), "A/testOne", 1)
            self.assertEqual(run.call_count, 1)
            self.assertEqual(json.loads(Path(temp, "ui-stall-1.json").read_text())["status"], "no-unique-app")

    def test_only_filtered_app_frames_survive(self):
        sample = "Private header\n12 Thread_14 com.apple.main-thread\n + 12 wait (in NekoWidget) /tmp/private 0x1234"
        with tempfile.TemporaryDirectory() as temp, patch.object(stalls, "command", side_effect=[(ROW, "ok"), (sample, "ok")]) as run:
            stalls.capture(DEVICE, Path(temp), "B/testThree", 2)
            self.assertEqual(run.call_args.args[0][:2], ["sample", "123"])
            self.assertEqual(run.call_args.kwargs["timeout"], 50)
            saved = Path(temp, "ui-stall-2.json").read_text()
            self.assertIn("main-thread", saved)
            self.assertIn("wait (in NekoWidget)", saved)
            self.assertNotRegex(saved, r"private|Private|0x1234|CoreSimulator")


if __name__ == "__main__":
    unittest.main()
