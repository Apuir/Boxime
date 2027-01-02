"""Only synthetic BoximePerf lines and fake process handles. Never start ADB."""

import contextlib
import io
import json
import subprocess
import unittest
from unittest.mock import patch

import android_perf as perf


def line(message, pid=123, second=101):
    return f"{second}.567   {pid}  99 I BoximePerf: {message}\n".encode()


def memory(total, pid=123, package=perf.PACKAGE):
    return f"** MEMINFO in pid {pid} [{package}] **\n{total}\n".encode()


class SummaryTest(unittest.TestCase):
    def test_release_timing_is_optional_and_bounded_by_touch_duration(self):
        log = (
            line("key_to_frame_ms=65 frame0_us=850 release_to_frame_ms=8") +
            line("key_to_frame_ms=47 frame0_us=105") +
            line("key_to_frame_ms=12 frame0_us=96 release_to_frame_ms=14") +
            line("key_to_frame_ms=25 frame0_us=8 release_to_frame_ms=9 extra=text")
        )
        metrics = perf.summarize(log, 101, {123}, [])["metrics"]
        self.assertEqual(metrics["frame0_us"]["n"], 3)
        self.assertEqual(metrics["release_to_frame_ms"]["n"], 1)
        self.assertEqual(metrics["release_to_frame_ms"]["max"], 8)

    def test_nearest_rank_and_strict_budget(self):
        values = list(range(100, 0, -1))
        self.assertEqual(perf.distribution(values, 85), {
            "n": 100, "target_lt": 85, "p50": 50, "p90": 90, "p95": 95,
            "p99": 99, "max": 100, "at_or_above_target": 16,
        })
        self.assertEqual(perf.distribution([], 25), {"n": 0, "target_lt": 25})

    def test_warm_popup_after_new_process_or_service_recreation(self):
        data = (
            line("popup_ms=45") + line("popup_ms=30", pid=99) +
            line("cold_start_ms=221") + line("cold_start_ms=7192", pid=99) +
            line("pss_kb=81920") + line("popup_ms=24") + line("pss_kb=87040") +
            line("popup_ms=32", pid=99) + line("cold_start_ms=7492", pid=99) +
            line("popup_ms=25", pid=99) + line("key_to_frame_ms=12 frame0_us=4001", pid=99)
        )
        result = perf.summarize(data, 101, {99}, [81920, 87040])
        metrics = result["metrics"]
        self.assertEqual(metrics["cold_start_ms"]["max"], 221)
        self.assertEqual(metrics["cold_start_ms"]["n"], 1)
        self.assertEqual(metrics["first_service_popup_ms"]["n"], 3)
        self.assertEqual(metrics["warm_popup_ms"]["n"], 2)
        self.assertEqual(metrics["warm_popup_ms"]["at_or_above_target"], 1)
        self.assertEqual(result["ignored_process_age_samples"], 2)
        self.assertEqual(metrics["popup_pss_mib"]["p50"], 80)
        self.assertEqual(metrics["resident_pss_mib"]["at_or_above_target"], 1)
        self.assertEqual(metrics["key_to_frame_ms"]["at_or_above_target"], 1)
        self.assertEqual(metrics["frame0_us"]["max"], 4001)

    def test_incomplete_stale_and_unexpected_records_are_excluded(self):
        data = (
            line("popup_ms=90", second=100) + line("cold_start_ms=220") +
            line("popup_ms=39", pid=80) + line("cold_start_ms=3600", pid=80) +
            line("popup_ms=21", pid=72) + line("pss_kb=81920", pid=72) +
            line("popup_ms=16") + line("key_to_frame_ms=11 frame0_us=60 unexpected=test") +
            line("pss_kb=90120").replace(b"BoximePerf", b"OtherTag") +
            line("popup_ms=15\xff") + line("key_to_frame_ms=-1 frame0_us=4000")
        )
        result = perf.summarize(data, 101, set(), [])
        self.assertEqual(result["ignored_process_age_samples"], 2)
        self.assertEqual(result["incomplete_popups"], 1)
        self.assertEqual(result["unclassified_popups"], 1)
        for key in ("warm_popup_ms", "cold_start_ms", "key_to_frame_ms", "frame0_us"):
            self.assertEqual(result["metrics"][key]["n"], 0)
        self.assertEqual(result["metrics"]["popup_pss_mib"]["n"], 1)
        self.assertNotIn("unexpected", json.dumps(result))

    def test_only_expected_process_and_summary_formats_are_accepted(self):
        self.assertEqual(perf.parse_pss(memory(" TOTAL PSS: 81234 TOTAL RSS: 96000"), 123), 81234)
        self.assertEqual(perf.parse_pss(memory("  TOTAL  76213  22222  222"), 123), 76213)
        self.assertEqual(perf.parse_pss(memory("  TOTAL: 71234  TOTAL SWAP PSS: 99"), 123), 71234)
        for sample in (
            b"TOTAL PSS: 1024", memory("TOTAL PSS: 1024", pid=42),
            memory("TOTAL PSS: 1024", package="other"),
            memory("TOTAL PSS: 0"), memory("TOTAL RSS: 2024"),
            memory("TOTAL PSS: 11") + memory("TOTAL PSS: 12"),
        ):
            self.assertIsNone(perf.parse_pss(sample, 123))


class CollectionTest(unittest.TestCase):
    def setUp(self):
        self.log = line("popup_ms=14") + line("key_to_frame_ms=13 frame0_us=31")
        self.reader = self.enter_patch("subprocess.Popen").return_value
        self.reader.__enter__.return_value = self.reader
        self.reader.poll.return_value = 0
        self.reader.communicate.side_effect = [
            subprocess.TimeoutExpired(["mock"], 3), (self.log, None),
        ]
        self.shell = self.enter_patch("subprocess.run")
        self.shell.side_effect = self.respond
        self.enter_patch("time.sleep")
        self.commands = []
        self.initial = b"123 5678"
        self.current = b"123 5678"
        self.packages = b"package:com.boxime.ime uid:10101\npackage:com.boxime.ime.demo uid:10102"

    def enter_patch(self, name):
        mock = patch(name)
        value = mock.start()
        self.addCleanup(mock.stop)
        return value

    def respond(self, command, **kwargs):
        self.assertEqual(command[:4], ["adb", "-s", "synthetic-host", "shell"])
        self.assertNotIn("shell", kwargs)
        key = tuple(command[4:])
        self.commands.append(key)
        if key == ("pidof", perf.PACKAGE):
            output = self.initial if self.commands.count(key) == 1 else self.current
            return subprocess.CompletedProcess(command, 0 if output else 1, output)
        data = {
            ("am", "get-current-user"): b"0",
            ("cmd", "package", "list", "packages", "-U", "--user", "0", perf.PACKAGE): self.packages,
            ("date", "+%s"): b"100",
            ("dumpsys", "meminfo", "-s", "123"): memory("TOTAL PSS: 81920"),
        }
        return subprocess.CompletedProcess(command, 0, data[key])

    def invoke(self):
        stdout, stderr = io.StringIO(), io.StringIO()
        with patch("sys.argv", ["perf", "--serial", "synthetic-host", "--seconds", "3"]), \
                contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            status = perf.main()
        self.assertNotIn("synthetic-host", stdout.getvalue() + stderr.getvalue())
        return status, stdout.getvalue()

    def test_only_filtered_logcat_and_read_only_commands(self):
        status, out = self.invoke()
        self.assertEqual(status, 0)
        subprocess.Popen.assert_called_once_with(
            ["adb", "-s", "synthetic-host", "logcat", "-b", "main", "--uid=10101",
             "-v", "threadtime", "-v", "epoch", "-T", "1", "BoximePerf:I", "*:S"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        self.reader.terminate.assert_called_once()
        result = json.loads(out)
        self.assertEqual(result["metrics"]["resident_pss_mib"]["n"], 3)
        self.assertEqual(result["metrics"]["warm_popup_ms"]["p50"], 14)
        self.assertNotIn("10101", out)
        self.assertNotIn("BoximePerf", out)

    def test_no_process_then_new_process_disappears_before_memory_sampling(self):
        self.initial = self.current = b""
        self.reader.communicate.side_effect = [
            subprocess.TimeoutExpired(["mock"], 3),
            (line("popup_ms=35") + line("cold_start_ms=211"), None),
        ]
        status, out = self.invoke()
        self.assertEqual(status, 0)
        metrics = json.loads(out)["metrics"]
        self.assertEqual(metrics["cold_start_ms"]["n"], 1)
        self.assertEqual(metrics["resident_pss_mib"]["n"], 0)
        self.assertFalse(any(cmd[0] == "dumpsys" for cmd in self.commands))

    def test_missing_metrics_are_not_a_pass(self):
        self.reader.communicate.side_effect = [
            subprocess.TimeoutExpired(["mock"], 3), (line("unknown=secret"), None),
        ]
        status, out = self.invoke()
        self.assertEqual(status, 1)
        self.assertNotIn("secret", out)
        self.assertFalse(any(cmd[0] == "dumpsys" for cmd in self.commands))

    def test_missing_uid_must_not_fall_back_to_reading_all_logs(self):
        self.packages = b"package:com.boxime.ime.demo uid:10001"
        self.assertEqual(self.invoke(), (2, ""))
        subprocess.Popen.assert_not_called()

    def test_early_disconnect_rejects_partial_samples(self):
        self.reader.communicate.side_effect = [(self.log, None)]
        self.assertEqual(self.invoke(), (2, ""))
        subprocess.Popen.assert_called_once()


if __name__ == "__main__":
    unittest.main()
