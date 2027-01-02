#!/usr/bin/env python3
"""Read-only Android IME telemetry. See scripts/android_perf.md for measurement boundaries."""

import argparse
import json
import math
import re
import subprocess
import sys
import time
from collections import defaultdict

PACKAGE = "com.boxime.ime"
# Same units as BoximeInputMethodService, except for memory converted from KiB.
LIMITS = {
    "cold_start_ms": 250,
    "first_service_popup_ms": None,
    "warm_popup_ms": 25,
    "key_to_frame_ms": 12,
    "release_to_frame_ms": None,
    "frame0_us": 5000,
    "popup_pss_mib": None,
    "resident_pss_mib": 85,
}
# Match the entire record so adding a field such as a key label cannot leak it.
EVENT = re.compile(
    rb"(\d{1,12})\.\d+\s+(\d{1,10})\s+\d+\s+I\s+BoximePerf\s*:\s*"
    rb"(?:(popup_ms|cold_start_ms|pss_kb)=(\d{1,12})|"
    rb"key_to_frame_ms=(\d{1,12}) frame0_us=(\d{1,12})(?: release_to_frame_ms=(\d{1,12}))?)"
)


def distribution(values, limit):
    """Nearest rank percentiles. Missing samples have no pass/fail verdict."""
    n = len(values)
    result = {"n": n, "target_lt": limit}
    if n:
        ordered = sorted(values)
        for p in (50, 90, 95, 99):
            result[f"p{p}"] = ordered[math.ceil(p * n / 100) - 1]
        result["max"] = ordered[-1]
        if limit is not None:
            result["at_or_above_target"] = sum(v >= limit for v in ordered)
    return result


def events(log, start_second):
    for line in log.splitlines():
        match = EVENT.fullmatch(line.strip())
        if match and int(match[1]) >= start_second:
            yield match


def summarize(log, start_second, already_running, resident_kib):
    metrics = defaultdict(list)
    pending = {}
    seen = set(already_running)
    ignored = 0
    unclassified = 0
    for match in events(log, start_second):
        pid = int(match[2])
        name = match[3]
        # The first popup is followed immediately by cold_start_ms. A service
        # recreation in the same process also prints its *process age* here.
        popup = pending.pop(pid, None)
        if name == b"cold_start_ms":
            age = int(match[4])
            if popup is not None:
                metrics["first_service_popup_ms"].append(popup)
            # A process that started before the sampling window can also be
            # absent from pidof if it started between the two shell queries.
            max_age = (int(match[1]) - start_second + 1) * 1000
            if popup is not None and pid not in seen and popup <= age < max_age:
                metrics["cold_start_ms"].append(age)
            else:
                ignored += 1
            seen.add(pid)
            continue
        if popup is not None:
            if pid in seen:
                metrics["warm_popup_ms"].append(popup)
            else:
                # We missed the initial event or cold_start_ms was dropped.
                unclassified += 1
        if name == b"popup_ms":
            pending[pid] = int(match[4])
            if popup is not None:
                seen.add(pid)
        else:
            seen.add(pid)
            if name == b"pss_kb":
                metrics["popup_pss_mib"].append(round(int(match[4]) / 1024, 4))
            else:
                metrics["key_to_frame_ms"].append(int(match[5]))
                metrics["frame0_us"].append(int(match[6]))
                if match[7] is not None and int(match[7]) <= int(match[5]):
                    metrics["release_to_frame_ms"].append(int(match[7]))
    metrics["resident_pss_mib"] = [round(x / 1024, 4) for x in resident_kib]
    return {
        "source": "android_boxime_perf",
        "process_running_at_start": bool(already_running),
        "ignored_process_age_samples": ignored,
        "unclassified_popups": unclassified,
        "incomplete_popups": len(pending),
        "metrics": {k: distribution(metrics[k], target) for k, target in LIMITS.items()},
    }


def parse_pss(data, pid):
    headers = re.findall(rb"MEMINFO in pid (\d+) \[([^\]]+)\]", data)
    if headers != [(str(pid).encode(), PACKAGE.encode())]:
        return None
    # Some releases label the PSS summary "TOTAL:"; the full table has no colon.
    found = re.search(rb"\bTOTAL PSS:\s*(\d+)\b", data)
    if not found:
        found = re.search(rb"^\s*TOTAL:?[ \t]+(\d+)\b", data, re.MULTILINE)
    if found:
        return int(found[1]) or None
    return None


def collect(serial, seconds):
    prefix = ["adb", "-s", serial]

    def shell(*args, allow_empty=False):
        task = subprocess.run(
            [*prefix, "shell", *args], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=10, check=False,
        )
        # pidof returns 1 if there is no process. Other errors are not a cold start.
        if allow_empty and task.returncode == 1 and not task.stdout:
            return b""
        if task.returncode:
            raise RuntimeError("ADB 读取失败，请检查设备授权和 Android 工具版本")
        return task.stdout.strip()

    user = shell("am", "get-current-user")
    if not user.isdigit():
        raise RuntimeError("无法确认当前 Android 用户")
    packages = shell("cmd", "package", "list", "packages", "-U", "--user", user.decode(), PACKAGE)
    uids = re.findall(rb"^package:com\.boxime\.ime[ \t]+uid:(\d+)$", packages, re.MULTILINE)
    if len(uids) != 1:
        raise RuntimeError("当前用户未安装 Boxime 或无法唯一确定其 UID")
    pids = shell("pidof", PACKAGE, allow_empty=True).split()
    if not all(pid.isdigit() for pid in pids):
        raise RuntimeError("无法确定已有进程")
    epoch = shell("date", "+%s")
    if not epoch.isdigit():
        raise RuntimeError("无法读取设备时钟")
    # -T 1 can replay one old line. Start in the next whole device second
    # without clearing the user's log, and never switch to unfiltered logcat.
    start = int(epoch) + 1
    time.sleep(1.05)
    command = [
        *prefix, "logcat", "-b", "main", "--uid=" + uids[0].decode(),
        "-v", "threadtime", "-v", "epoch", "-T", "1", "BoximePerf:I", "*:S",
    ]
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as reader:
        print(f"已开始采样，请在 {seconds} 秒内手动弹出键盘并输入测试音节。", file=sys.stderr)
        try:
            reader.communicate(timeout=seconds)
        except subprocess.TimeoutExpired:
            reader.terminate()
            data, _ = reader.communicate(timeout=5)
        else:
            raise RuntimeError("日志流提前结束，请确认设备连接及 logcat 的 --uid 支持")
        finally:
            if reader.poll() is None:
                reader.kill()
                reader.wait()

    # Keep the relatively expensive meminfo request outside the timing window.
    # Multiple profiles may run the same package. Only query memory for the
    # last process that emitted an accepted event under the selected UID.
    pid = None
    for record in events(data, start):
        pid = int(record[2])
    resident = []
    if pid:
        print("按键采样结束，请保持键盘静止，正在读取常驻 PSS。", file=sys.stderr)
        for _ in range(3):
            time.sleep(1)
            if str(pid).encode() not in shell("pidof", PACKAGE, allow_empty=True).split():
                break
            pss = parse_pss(shell("dumpsys", "meminfo", "-s", str(pid)), pid)
            if pss is not None:
                resident.append(pss)
    report = summarize(data, start, {int(pid) for pid in pids}, resident)
    report["duration_s"] = seconds
    return report


def main():
    parser = argparse.ArgumentParser(description="只读采样 Boxime 的 Android 首帧、按键及内存指标")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--serial", help="已授权测试设备的 ADB 序列号")
    source.add_argument("--self-test", action="store_true", help="仅使用合成记录自检，不调用 ADB")
    parser.add_argument("--seconds", type=int, default=45, help="采样时长，1 到 300 秒")
    args = parser.parse_args()
    if args.self_test:
        import unittest
        import test_android_perf

        suite = unittest.defaultTestLoader.loadTestsFromModule(test_android_perf)
        return 0 if unittest.TextTestRunner().run(suite).wasSuccessful() else 1
    if not 1 <= args.seconds <= 300:
        parser.error("--seconds 必须介于 1 和 300 之间")
    try:
        result = collect(args.serial, args.seconds)
    except (OSError, subprocess.SubprocessError, RuntimeError) as error:
        print(str(error) if isinstance(error, RuntimeError) else "ADB 不可用、采样超时或连接中断", file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, indent=2))
    metrics = result["metrics"]
    if not any(v["n"] for key, v in metrics.items() if key != "resident_pss_mib"):
        print("没有可用的 BoximePerf 记录，请确认测试键盘已启用并产生按键。", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
