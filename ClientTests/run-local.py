#!/usr/bin/env python3
"""通过候选进程的继承管道验证原生客户端。stdout 可由本地测试员保存。"""

import argparse
import ctypes
import json
import os
import pathlib
import queue
import statistics
import subprocess
import threading
import time
import uuid


class Candidate:
    def __init__(self, app, *arguments, preferences_id=None):
        env = dict(os.environ, PS_QA_PREFERENCES_ID=preferences_id) if preferences_id else None
        self.proc = subprocess.Popen(
            [app / "Contents/MacOS/PerformanceStatus", "--qa", *arguments],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env,
        )
        self.messages = queue.Queue()
        self.records = []
        self.reader = threading.Thread(target=self.read, daemon=True)
        self.reader.start()

    def read(self):
        for line in self.proc.stdout:
            self.messages.put(json.loads(line))
        self.messages.put(None)

    def send(self, *commands):
        self.proc.stdin.write("\n".join(commands) + "\n")
        self.proc.stdin.flush()

    def wait(self, event, predicate=lambda _: True, timeout=12):
        until = time.monotonic() + timeout
        while time.monotonic() < until:
            try:
                item = self.messages.get(timeout=max(0, until - time.monotonic()))
            except queue.Empty:
                break
            if item is None:
                raise AssertionError(f"候选提前退出，等待 {event}")
            self.records.append(item)
            if item["event"] == event and predicate(item):
                return item
        raise AssertionError(f"等待 {event} 超时，最近事件 {self.records[-5:]}")

    def window(self, **expected):
        self.send("inspect")
        state = self.wait("inspect")
        for key, value in expected.items():
            assert state[key] == value, (key, value, state)
        return state

    def finish(self):
        self.send("quit")
        start = time.monotonic()
        self.wait("terminating")
        self.wait("stopped")
        self.proc.wait(timeout=2)
        duration = time.monotonic() - start
        assert self.proc.returncode == 0 and duration <= 2, (self.proc.returncode, duration)
        print(f"完全退出 {duration:.3f} s，进程返回 0", flush=True)

    def cleanup(self):
        if self.proc.poll() is None:
            try:
                self.send("dismiss-menu", "quit")
                self.proc.wait(timeout=3)
            except (BrokenPipeError, subprocess.TimeoutExpired):
                if self.proc.poll() is None:
                    self.proc.terminate()
                    self.proc.wait(timeout=3)
        self.reader.join(timeout=2)
        while not self.messages.empty():
            item = self.messages.get_nowait()
            if item is not None:
                self.records.append(item)


def window_frame(candidate, predicate=lambda _: True):
    return candidate.wait("present", lambda row: row["surface"] == "window" and predicate(row))


def screenshot(window, output, key="windowNumber"):
    subprocess.run(["/usr/sbin/screencapture", "-l", str(window[key]),
                    "-x", "-o", str(output)], check=True)
    assert output.stat().st_size > 1000, output


def real(candidate, captures):
    candidate.wait("qaReady", lambda row: not row["fixture"])
    first = candidate.window(visible=True, registered=True, width=900, height=680)
    expected = {"cpu", "memoryPct", "capacityUsed", "capacityFree", "diskRead", "diskWrite", "netRx", "netTx"}
    ready = window_frame(candidate, lambda row: all(
        row["fields"][field]["unit"] or row["fields"][field]["text"] == "无活动链路" for field in expected
    ))
    print("真机四类读数", {field: ready["fields"][field]["text"] for field in sorted(expected)}, flush=True)
    if captures:
        window_frame(candidate, lambda row: row["sequence"] >= ready["sequence"] + 10)
        for theme in ["light", "dark"]:
            candidate.send(theme)
            time.sleep(0.35)
            screenshot(candidate.window(visible=True), captures / f"real-{theme}.png")
    candidate.send("minimize")
    hidden = candidate.wait("hide", lambda row: row["trigger"] == "minimize")
    assert not hidden["visible"] and not hidden["miniaturized"] and hidden["receipt"]
    if captures:
        screenshot(hidden, captures / "real-receipt.png", "receiptWindowNumber")
    # Wait past both the 5s query interval and 10s expiry; do not mistake
    # cached capacity for fresh data after reopening the menu.
    candidate.wait("publish", lambda row: row["sequence"] >= hidden["sequence"] + 12, timeout=17)
    candidate.window(visible=False, receipt=False)
    assert not any(row["event"] == "attempt" and row["source"] == "capacity"
                   and row["timeNS"] > hidden["timeNS"] + 1_000_000_000 for row in candidate.records)
    latest = next(row for row in reversed(candidate.records)
                  if row["event"] == "present" and row["surface"] == "status")
    assert latest["chartUnits"] == {}, "未选择菜单栏统计图时不应生成后台曲线"
    candidate.send("menu")
    opened = candidate.wait("menuOpened")
    menu = candidate.wait("present", lambda row: row["surface"] == "menu" and row["sequence"] > opened["sequence"]
                          and row["fields"]["capacityFree"]["unit"], timeout=6)
    assert expected <= menu["fields"].keys()
    assert set(menu["chartUnits"]) == {"cpu", "memory"}
    print("重新打开菜单后容量恢复耗时 %.3f s" % ((menu["timeNS"] - opened["timeNS"]) / 1e9), flush=True)
    if captures:
        screenshot(opened, captures / "real-detail.png", "detailsWindowNumber")
    tracked = candidate.wait("present", lambda row: row["surface"] == "menu"
                             and row["timeNS"] - opened["timeNS"] >= 20_000_000_000, timeout=24)
    assert tracked["sequence"] >= menu["sequence"] + 17
    candidate.send("dismiss-menu")
    candidate.wait("menuClosed")
    candidate.send("reopen")
    restored = candidate.wait("restore")
    assert restored["window"] == first["window"] and restored["sequence"] > hidden["sequence"]
    print(f"真机后台序号 {hidden['sequence']} → {menu['sequence']} → {tracked['sequence']} → {restored['sequence']}，详情持续刷新超过 20 秒且复用同一窗口", flush=True)
    candidate.finish()


def injected(candidate, captures):
    candidate.wait("qaReady", lambda row: row["fixture"])
    first = candidate.window(visible=True)
    long_values = {"cpu": "100.0 %", "capacityUsed": "999.99 GB", "capacityFree": "12.34 TB",
                   "diskRead": "999.99 MB/s", "diskWrite": "12.34 GB/s"}
    frame = window_frame(candidate, lambda row: all(
        row["fields"][name]["text"] == text for name, text in long_values.items()
    ))
    assert frame["chartUnits"]["disk"] == "GB/s"
    candidate.window(statusMetrics=["cpu", "memory"], statusCharts=[], statusHasTrend=False)
    for actions, metric, fields in [
        (["metric-cpu"], "memory", {"memoryPct"}),
        (["metric-disk", "metric-memory"], "disk", {"diskRead", "diskWrite"}),
        (["metric-network", "metric-disk"], "network", {"netRx", "netTx"}),
        (["metric-cpu", "metric-network"], "cpu", {"cpu"}),
    ]:
        candidate.send(*actions, "charts-on")
        shown = candidate.wait("present", lambda row: row["surface"] == "status" and set(row["fields"]) == fields)
        state = candidate.window(statusMetric=metric, statusMetrics=[metric], statusHasTrend=True)
        for readout in shown["fields"].values():
            assert readout["text"] in state["statusTitle"], (metric, state["statusTitle"], readout)
    print("菜单栏四种指标、双方向读数、缩略趋势与切回 CPU 通过", flush=True)
    for theme in ["light", "dark"]:
        candidate.send(theme, "minimum")
        state = candidate.window(width=760, height=620)
        if captures:
            time.sleep(0.35)
            screenshot(state, captures / f"fixture-minimum-{theme}.png")

    candidate.send("conceal-status")
    for command, reason in [("minimize", "minimize"), ("close", "close"), ("hide", "exitButton")]:
        candidate.send(command)
        hidden = candidate.wait("hide", lambda row: row["trigger"] == reason)
        assert hidden["registered"] and not hidden["statusVisible"]
        assert hidden["receipt"] and not hidden["visible"] and not hidden["miniaturized"]
        candidate.send("restore", "restore")
        for _ in range(2):
            result = candidate.wait("restore")
            assert result["visible"] and result["window"] == first["window"] and not result["receipt"]
    time.sleep(3.2)
    candidate.window(visible=True, receipt=False)
    candidate.send("reveal-status", "fail-register", "hide")
    assert candidate.wait("hideFailed")["visible"]
    candidate.send("allow-register", "fail-receipt", "hide")
    assert candidate.wait("hideFailed")["visible"]
    candidate.send("allow-receipt", "hide")
    assert candidate.wait("hide")["receipt"]
    candidate.send("restore")
    candidate.wait("restore")
    print("三种收起和双重恢复、状态项隐藏、注册失败和回执失败通过", flush=True)

    candidate.send("freeze")
    candidate.wait("control", lambda row: row["command"] == "freeze")
    time.sleep(0.15)
    candidate.send("boundary-3s", "boundary-over-3s", "boundary-capacity")
    candidate.wait("boundary-3s")
    edge = window_frame(candidate)
    assert edge["fields"]["cpu"]["unit"] == "%"
    candidate.wait("boundary-over-3s")
    marker = window_frame(candidate)
    assert marker["fields"]["cpu"]["text"] == "更新中断" and marker["fields"]["capacityUsed"]["unit"] == "GB"
    assert marker["projectionNS"] == edge["projectionNS"] + 1
    candidate.wait("boundary-capacity")
    expired = window_frame(candidate)
    assert expired["fields"]["capacityUsed"]["text"] == "不可用"
    assert edge["sequence"] == marker["sequence"] == expired["sequence"]
    # 独立真实计时器在冻结期间撤下来源过期的原值。
    automatic = window_frame(candidate, lambda row: row["fields"]["cpu"]["text"] == "更新中断")
    assert automatic["sequence"] == marker["sequence"]
    candidate.send("unfreeze")
    window_frame(candidate, lambda row: row["sequence"] > marker["sequence"] and row["fields"]["cpu"]["text"] == "采样中")
    window_frame(candidate, lambda row: row["fields"]["cpu"]["unit"] == "%")
    candidate.send("capacity-hang")
    candidate.wait("busy", lambda row: row["source"] == "capacity", timeout=14)
    expired_capacity = window_frame(candidate, lambda row: row["fields"]["capacityUsed"]["text"] == "不可用")
    assert expired_capacity["fields"]["cpu"]["unit"] == "%"
    candidate.send("capacity-normal")
    window_frame(candidate, lambda row: row["fields"]["capacityUsed"]["text"] == "999.99 GB")
    candidate.send("disk-read-error")
    window_frame(candidate, lambda row: row["fields"]["diskRead"]["text"] == "不可用" and row["fields"]["diskWrite"]["unit"] == "GB/s")
    candidate.send("links-empty")
    window_frame(candidate, lambda row: row["fields"]["netRx"]["text"] == "无活动链路" and row["fields"]["netTx"]["text"] == "无活动链路")
    candidate.send("sleep")
    candidate.wait("sleep")
    window_frame(candidate, lambda row: row["fields"]["cpu"]["text"] == "采样中")
    candidate.send("wake", "values-long")
    candidate.wait("wake")
    window_frame(candidate, lambda row: row["fields"]["cpu"]["unit"] == "%")
    print(f"长值及统一图轴、截止投影（同序号 {marker['sequence']}）、单向失败、断链与注入睡醒通过", flush=True)
    candidate.send("hide")
    assert candidate.wait("hide")["receipt"]
    candidate.finish()


def active_child(candidate, captures):
    candidate.wait("qaReady", lambda row: not row["fixture"] and not row["lightweight"])
    candidate.wait("publish", lambda row: row["sequence"] >= 3)
    library = ctypes.CDLL(None, use_errno=True)
    children = (ctypes.c_int * 64)()
    path = ctypes.create_string_buffer(4096)
    arguments = ctypes.create_string_buffer(4096)
    deadline = time.monotonic() + 8
    observed = None
    while time.monotonic() < deadline and observed is None:
        count = library.proc_listchildpids(candidate.proc.pid, children, ctypes.sizeof(children))
        for child in children[:max(0, count)]:
            if library.proc_pidpath(child, path, ctypes.sizeof(path)) <= 0 or path.value != b"/usr/sbin/diskutil":
                continue
            # KERN_PROCARGS2 仅核对本候选已经识别出的 diskutil 子进程固定参数。
            mib = (ctypes.c_int * 3)(1, 49, child)
            length = ctypes.c_size_t(ctypes.sizeof(arguments))
            if library.sysctl(mib, 3, arguments, ctypes.byref(length), None, 0) != 0:
                continue
            argument_block = arguments.raw[ctypes.sizeof(ctypes.c_int):length.value]
            if b"\0info\0-plist\0/System/Volumes/Data\0" in argument_block:
                observed = child, time.clock_gettime_ns(time.CLOCK_MONOTONIC_RAW)
                break
        if observed is None:
            time.sleep(0.0005)
    assert observed, "未观测到正在运行的容量子进程"
    pid, observed_at = observed
    sent_at = time.clock_gettime_ns(time.CLOCK_MONOTONIC_RAW)
    candidate.send("quit")
    in_flight = library.proc_pidpath(pid, path, ctypes.sizeof(path)) > 0 and path.value == b"/usr/sbin/diskutil"
    assert in_flight, "容量子进程在退出命令刚写入时已返回"
    started = candidate.wait("terminating")
    stopped = candidate.wait("stopped", timeout=2)
    candidate.proc.wait(timeout=2)
    exited_at = time.clock_gettime_ns(time.CLOCK_MONOTONIC_RAW)
    assert candidate.proc.returncode == 0
    assert observed_at <= sent_at <= started["timeNS"] <= stopped["timeNS"] <= exited_at
    assert exited_at - sent_at < 2_000_000_000
    latest = next(row["readID"] for row in reversed(candidate.records)
                  if row["event"] == "attempt" and row["source"] == "capacity")
    assert not any(row["event"] == "endpoint" and row.get("readID") == latest for row in candidate.records)
    assert not any(row["event"] == "terminationDeadline" for row in candidate.records)
    time.sleep(0.1)
    still_running = library.proc_pidpath(pid, path, ctypes.sizeof(path)) > 0
    assert not still_running, "容量子进程在候选退出后仍然存在"
    proof = {"event": "childTerminationVerified", "pid": pid, "seenNS": observed_at,
             "quitSentNS": sent_at, "capacityReadID": latest,
             "terminatingNS": started["timeNS"], "stoppedNS": stopped["timeNS"], "exitedNS": exited_at,
             "version": started["version"]}
    candidate.records.append(proof)
    print("在真实容量子进程存活时发送退出，回收与退出已核验", proof, flush=True)


def settings(app, records):
    suite = str(uuid.uuid4())
    all_modules = {"cpu", "memory", "disk", "network", "swap", "battery", "processes"}
    for restarting in (False, True):
        candidate = Candidate(app, "--fixtures", preferences_id=suite)
        try:
            candidate.wait("qaReady")
            if restarting:
                state = candidate.window(statusMetric="network")
                assert set(state["visibleModules"]) == {"network", "battery"}
                candidate.send("reset-test-preferences")
            else:
                assert set(candidate.window()["visibleModules"]) == all_modules
                candidate.send("metric-network", "metric-cpu", "metric-memory")
                candidate.window(statusMetrics=["network"])
                candidate.send("hide-network")
                candidate.window(statusMetric="cpu", statusMetrics=["cpu"])
                candidate.send("hide-all", "reveal-status", "minimize")
                candidate.wait("hide")
                assert candidate.window(statusMetric="none", visible=False)["visibleModules"] == []
                candidate.wait("receiptDismissed")
                candidate.send("menu")
                candidate.wait("menuOpened")
                candidate.send("settings")
                candidate.window(settingsVisible=True)
                candidate.send("show-network", "show-battery")
                candidate.window(statusMetric="network")
            candidate.finish()
        finally:
            candidate.cleanup()
            records.extend(candidate.records)
    print("显示设置：隐藏后回退、全部隐藏后恢复、重启保留偏好通过", flush=True)


def check_compact_widths(candidate, groups, charts):
    # 最小化后逐个走过 15 种组合。先增再减，最后回到全选。
    selected = groups
    for mask in range(1, 1 << len(groups)):
        expected = [key for i, key in enumerate(groups) if mask & (1 << i)]
        for key in expected:
            if key not in selected:
                candidate.send("metric-" + key)
        for key in selected:
            if key not in expected:
                candidate.send("metric-" + key)
        state = candidate.window(visible=False, statusMetrics=expected,
                                 statusCharts=expected if charts else [], statusHasTrend=charts)
        columns = int("cpu" in expected or "memory" in expected) + int("disk" in expected) + int("network" in expected)
        limit = {1: 100, 2: 180, 3: 260}[columns]
        assert 0 < state["statusWidth"] <= limit, (expected, state["statusWidth"], limit)
        selected = expected


def multi_status(app, records):
    suite = str(uuid.uuid4()).upper()
    domain = "PerformanceStatus.qa." + suite
    all_groups = ["cpu", "memory", "disk", "network"]
    # 用隔离偏好模拟从旧版的单项设置升级。
    subprocess.run(["defaults", "write", domain, "menuBarMetric", "-string", "disk"], check=True)
    for selection in (["cpu", "disk"], ["memory", "network"], ["network"]):
        candidate = Candidate(app, "--fixtures", preferences_id=suite)
        try:
            candidate.wait("qaReady")
            candidate.window(statusMetrics=selection)
            if selection == ["cpu", "disk"]:
                window_frame(candidate, lambda row: row["sequence"] >= 3)
                candidate.send("minimize")
                hidden = candidate.wait("hide")
                candidate.send("metric-network", "metric-memory")
                fields = {"cpu", "memoryPct", "diskRead", "diskWrite", "netRx", "netTx"}
                shown = candidate.wait("present", lambda row: row["surface"] == "status"
                                       and row["sequence"] > hidden["sequence"] and set(row["fields"]) == fields)
                state = candidate.window(visible=False, statusMetrics=all_groups, statusHasTrend=False, statusCharts=[])
                assert all(v["text"] in state["statusTitle"] for v in shown["fields"].values())
                check_compact_widths(candidate, all_groups, charts=False)
                candidate.window(statusWidth=state["statusWidth"])
                candidate.send("charts-on")
                check_compact_widths(candidate, all_groups, charts=True)
                candidate.send("charts-off")
                candidate.window(statusWidth=state["statusWidth"], statusCharts=[])
                candidate.send("hide-disk")
                candidate.window(statusMetrics=["cpu", "memory", "network"])
                candidate.send("show-disk")
                candidate.window(statusMetrics=all_groups)
                candidate.send("metric-disk", "metric-cpu", "restore")
                candidate.window(visible=True, statusMetrics=["memory", "network"])
            elif selection == ["memory", "network"]:
                candidate.send("metric-memory", "metric-network")
                candidate.window(statusMetrics=["network"])
            else:
                candidate.send("reset-test-preferences")
            candidate.finish()
        finally:
            candidate.cleanup()
            records.extend(candidate.records)
    print("菜单栏多选、最小化同帧刷新、隐藏恢复、旧偏好与重启保留组合和单项通过", flush=True)


def chart_preferences(app, records):
    suite = str(uuid.uuid4()).upper()
    groups = ["cpu", "memory", "disk", "network"]
    for phase in range(3):
        candidate = Candidate(app, "--fixtures", preferences_id=suite)
        try:
            candidate.wait("qaReady")
            window_frame(candidate, lambda r: r["sequence"] >= 3)
            if phase == 0:
                candidate.window(statusCharts=[], statusHasTrend=False)
                candidate.send("metric-disk", "metric-network", "minimize")
                candidate.wait("hide")
                base = candidate.window(statusMetrics=groups, visible=False, statusCharts=[])
                for metric, meaning in zip(groups, ["使用率", "圆环", "上读下写", "上收下发"]):
                    candidate.send("chart-" + metric)
                    info = candidate.window(statusCharts=[metric], statusMetrics=groups, visible=False)
                    assert meaning in info["statusTitle"]
                    candidate.send("chart-" + metric)
                    candidate.window(statusCharts=[], statusWidth=base["statusWidth"])
                candidate.send("chart-memory", "chart-network", "hide-network")
                candidate.window(statusCharts=["memory"])
                candidate.send("show-network")
                candidate.window(statusCharts=["memory", "network"])
            elif phase == 1:
                candidate.window(statusMetrics=groups, statusCharts=["memory", "network"])
                candidate.send("charts-on", "values-zero")
                window_frame(candidate, lambda r: r["fields"]["diskRead"]["text"] == "0 B/s")
                info = candidate.window(statusCharts=groups)
                candidate.send("links-empty")
                window_frame(candidate, lambda r: r["fields"]["netRx"]["text"] == "无活动链路")
                candidate.window(statusWidth=info["statusWidth"])
                candidate.send("charts-off")
                candidate.window(statusCharts=[], statusMetrics=groups)
            else:
                candidate.window(statusCharts=[], statusMetrics=groups, statusHasTrend=False)
                candidate.send("reset-test-preferences")
            candidate.finish()
        finally:
            candidate.cleanup()
            records.extend(candidate.records)
    print("统计图默认关闭、逐项开关、隐藏恢复、断网、零读写和重启保存通过", flush=True)


def appearance_preferences(app, records):
    suite = str(uuid.uuid4()).upper()
    tones = ["theme", "neutral", "mint", "sky", "lilac", "apricot", "rose", "sage"]
    for phase in range(3):
        candidate = Candidate(app, "--fixtures", preferences_id=suite)
        try:
            candidate.wait("qaReady")
            window_frame(candidate, lambda row: row["sequence"] >= 2)
            if phase == 0:
                initial = candidate.window(mode="system", background="theme")
                candidate.send("dark", "settings", "palette-ultraviolet", "palette-menu-forest")
                candidate.wait("settingsOpened")
                candidate.window(windowStyle="dark", settingsStyle="dark")
                for mode in ["dark", "light"]:
                    candidate.send("mode-" + mode)
                    for tone in tones:
                        candidate.send("background-" + tone)
                        candidate.window(mode=mode, windowStyle=mode, settingsStyle=mode,
                                         background=tone, theme="ultraviolet", menuTheme="forest",
                                         statusWidth=initial["statusWidth"])
                candidate.send("background-sky", "palette-sunset", "close-settings", "minimize")
                candidate.wait("hide")
                candidate.send("menu")
                candidate.wait("menuOpened")
                candidate.window(visible=False, background="sky", theme="sunset",
                                 menuTheme="forest", detailStyle="light")
                candidate.send("dismiss-menu", "restore")
                candidate.wait("restore")
                candidate.window(windowStyle="light", visible=True)
            elif phase == 1:
                candidate.window(mode="light", windowStyle="light", background="sky",
                                 theme="sunset", menuTheme="forest")
                candidate.send("settings")
                candidate.wait("settingsOpened")
                candidate.window(settingsStyle="light")
                candidate.send("light", "mode-dark")
                candidate.window(windowStyle="dark", settingsStyle="dark")
                candidate.send("mode-system")
                candidate.window(windowStyle="light", settingsStyle="light")
                candidate.send("dark")
                candidate.window(windowStyle="dark", settingsStyle="dark")
                candidate.send("background-theme", "close-settings")
            else:
                candidate.window(mode="system", background="theme", theme="sunset", menuTheme="forest")
                candidate.send("reset-test-preferences")
            candidate.finish()
        finally:
            candidate.cleanup()
            records.extend(candidate.records)
    print("三种外观、八种背景选项、独立配色、菜单及设置同步和重启恢复通过", flush=True)


def theme_preferences(app, records):
    suite = str(uuid.uuid4()).upper()
    palettes = ["aurora", "glacier", "ultraviolet", "sunset", "blossom", "forest"]
    for phase in range(3):
        candidate = Candidate(app, "--fixtures", preferences_id=suite)
        try:
            candidate.wait("qaReady")
            window_frame(candidate, lambda row: row["sequence"] >= 2)
            if phase == 0:
                initial = candidate.window(theme="aurora", menuTheme="aurora", followsTheme=True, template=False)
                for name in palettes:
                    candidate.send("palette-" + name)
                    candidate.window(theme=name, menuTheme=name, followsTheme=True, statusWidth=initial["statusWidth"])
                candidate.send("minimize")
                candidate.wait("hide")
                candidate.send("menu")
                candidate.wait("menuOpened")
                for name in palettes:
                    candidate.send("palette-menu-" + name)
                    candidate.window(visible=False, theme="forest", menuTheme=name, followsTheme=False,
                                     template=False, statusMetrics=["cpu", "memory"], statusWidth=initial["statusWidth"])
                candidate.send("palette-menu-sunset", "dismiss-menu")
                candidate.wait("menuClosed")
                candidate.send("palette-glacier")
                candidate.window(theme="glacier", menuTheme="sunset", followsTheme=False, visible=False)
            elif phase == 1:
                candidate.window(theme="glacier", menuTheme="sunset", followsTheme=False)
                candidate.send("palette-follow", "palette-ultraviolet")
                candidate.window(theme="ultraviolet", menuTheme="ultraviolet", followsTheme=True, template=False)
            else:
                candidate.window(theme="ultraviolet", menuTheme="ultraviolet", followsTheme=True)
                candidate.send("reset-test-preferences")
            candidate.finish()
        finally:
            candidate.cleanup()
            records.extend(candidate.records)
    print("六套主题、收起后独立切色、恢复跟随、两次重启及原宽度验证通过", flush=True)


def placement_preferences(app, records):
    suite = str(uuid.uuid4())
    saved = None
    for phase in range(3):
        c = Candidate(app, "--fixtures", preferences_id=suite)
        try:
            c.wait("qaReady")
            window_frame(c, lambda f: f["sequence"] >= 3)
            if phase == 0:
                c.window(location="menu", stripVisible=False, economy=False)
                c.send("metric-disk", "metric-network", "charts-on", "pin", "economy-on")
                start = c.window(location="floating", stripVisible=True, folded=False)
                assert 0 < start["statusWidth"] <= 36
                c.send("minimize")
                c.wait("hide")
                c.send("conceal-status")
                c.wait("publish", lambda f: f["sequence"] > start["sequence"] + 5)
                expanded = c.window(visible=False, statusVisible=False, stripVisible=True, folded=False)
                assert expanded["economy"]
                updates = [r["sequence"] for r in c.records if r["event"] == "present" and r["surface"] == "status"
                           and r["sequence"] > start["sequence"]]
                assert len(updates) >= 2 and all(y - x == 2 for x, y in zip(updates, updates[1:])), updates
                c.send("strip-fold")
                folded = c.window(stripVisible=True, folded=True, dashboardLive=False)
                assert folded["stripWidth"] < expanded["stripWidth"]
                c.wait("publish", lambda row: row["sequence"] >= folded["sequence"] + 2)
                idle = c.window(folded=True)
                assert idle["sequence"] > folded["sequence"]
                assert not any(row["event"] == "present" and row["sequence"] > folded["sequence"]
                               for row in c.records), "只有折叠图标时不应持续生成展示帧"
                c.send("strip-fold", "strip-menu")
                c.wait("menuOpened")
                opened = c.wait("present", lambda r: r["surface"] == "menu")
                assert opened["sequence"] >= idle["sequence"]
                c.wait("present", lambda r: r["surface"] == "menu" and r["sequence"] == opened["sequence"] + 1)
                c.send("dismiss-menu")
                c.wait("menuClosed")
                c.send("reveal-status", "restore", "location-both")
                c.wait("restore")
                widths = []
                for size in ["small", "regular", "large"]:
                    c.send("size-" + size)
                    state = c.window(size=size, location="both", stripVisible=True)
                    widths.append((state["statusWidth"], state["stripWidth"]))
                assert all(a[0] < b[0] and a[1] < b[1] for a,b in zip(widths, widths[1:]))
                c.send("layout-inline", "icons-mono", "side-right")
                single = c.window(layout="inline", icons="mono", side="right")
                assert single["statusWidth"] > widths[-1][0]
                c.send("icons-text")
                plain = c.window(icons="text", statusCharts=[])
                assert plain["statusWidth"] < single["statusWidth"]
                c.send("icons-mono", "layout-compact")
                corners = []
                for corner in ["topLeft", "topRight", "bottomLeft", "bottomRight"]:
                    c.send("corner-" + corner)
                    state = c.window(corner=corner)
                    corners.append((state["stripX"],state["stripY"]))
                assert len(set(corners)) == 4, corners
                c.send("strip-move")
                custom = c.window()
                saved = (custom["stripX"], custom["stripY"])
                assert saved not in corners
                c.send("strip-fold")
                c.window(folded=True)
            elif phase == 1:
                c.window(location="both", economy=True, size="large", icons="mono", side="right",
                         layout="compact", stripVisible=True, folded=True)
                c.send("strip-fold")
                recovered = c.window(folded=False, stripVisible=True)
                assert (recovered["stripX"], recovered["stripY"]) == saved
                c.send("location-icon")
                assert c.window(stripVisible=False)["statusWidth"] <= 36
                c.send("style-reset")
                c.window(location="menu", icons="color", size="regular", side="left", stripVisible=False)
            else:
                c.window(location="menu", layout="compact", stripVisible=False)
                c.send("reset-test-preferences")
            c.finish()
        finally:
            c.cleanup()
            records.extend(c.records)
    print("读数位置、手动收起、模拟菜单隐藏、图标与字号、四角与自定义位置、重启恢复通过", flush=True)


def grid_preferences(app, records):
    suite = str(uuid.uuid4())
    full = ["cpu", "memory", "diskRead", "diskWrite", "netRx", "netTx"]
    for restart in (False, True):
        c = Candidate(app, "--fixtures", preferences_id=suite)
        try:
            c.wait("qaReady")
            c.wait("publish", lambda row: row["sequence"] >= 3)
            if not restart:
                c.window(layout="compact", slots=[])
                c.send("metric-disk", "metric-network", "layout-custom")
                c.window(slots=full, menuColumns=3)
                c.send("count-1", "cell-0-netTx", "charts-on")
                single = c.window(slots=["netTx"], menuColumns=1, statusMetrics=["network"])
                assert "网络发送" in single["statusTitle"] and "网络接收" not in single["statusTitle"]
                c.send("remove-0", "count-0", "count-7")
                c.window(slots=["netTx"])
                c.send("minimize")
                c.wait("hide")
                c.wait("present", lambda r: r["surface"] == "status" and set(r["fields"]) == {"netTx"}
                       and r["sequence"] > single["sequence"])
                for field in full:
                    c.send("cell-0-" + field)
                    c.window(slots=[field])
                c.send("cell-0-cpu", "count-6", "columns-6", "charts-on")
                wide = c.window(slots=full, menuColumns=6)
                c.send("columns-1", "location-both")
                vertical = c.window(stripVisible=True, slots=full, menuColumns=3, stripColumns=1)
                assert wide["statusWidth"] > vertical["statusWidth"] > single["statusWidth"]
                for count in range(1, 7):
                    c.send(f"count-{count}")
                    for columns in range(1, count + 1):
                        c.send(f"columns-{columns}")
                        r = c.window(stripColumns=columns, slots=full[:count],
                                     menuColumns=max(columns, (count+1)//2))
                        assert r["stripHeight"] == 12 + 21*((count + columns - 1)//columns)
                c.send("count-4", "columns-2", "cell-0-diskWrite", "cell-1-netRx", "remove-2")
                c.window(slots=["diskWrite", "netRx", "cpu"])
                c.send("hide-disk", "cell-0-cpu")
                c.window(slots=["cpu", "netRx"])
                c.send("show-disk", "icons-text", "economy-on")
                c.window(slots=["diskWrite", "cpu", "netRx"], statusCharts=[])
                c.send("layout-inline")
                c.window(slots=[], statusMetrics=["cpu", "memory", "disk", "network"])
                c.send("layout-custom")
            else:
                c.window(layout="custom", location="both", slots=["diskWrite", "cpu", "netRx"],
                         stripColumns=2, menuColumns=2, economy=True, icons="text")
                c.send("hide-all")
                c.window(slots=[], stripVisible=False)
                c.send("show-all")
                c.window(slots=["diskWrite", "cpu", "netRx"], stripVisible=True)
                c.send("style-reset")
                c.window(layout="compact", slots=[], location="menu")
                c.send("reset-test-preferences")
            c.finish()
        finally:
            c.cleanup()
            records.extend(c.records)
    print("独立六项、1×1、21 种行列组合、交换与替换、隐藏恢复、布局切换、重启和重置通过", flush=True)


def measure_usage(app, records, seconds, background=False, economy=False):
    """Profile an isolated process; do not log process names or change real preferences."""
    c = Candidate(app, "--usage-only")
    def measure(label, visible):
        def sample():
            c.send("usage")
            usage = c.wait("usage")
            state = c.window(visible=visible, statusMetrics=["cpu", "memory", "disk", "network"],
                             statusCharts=[] if label in ("noCharts", "folded") else ["cpu", "memory"])
            if background:
                assert state["location"] == ("menu" if label == "menu" else "floating")
                assert state["stripVisible"] == (label != "menu")
                assert state["folded"] == (label == "folded")
            return usage, state["sequence"]

        start = time.monotonic()
        points = [sample()]
        for offset in range(5, seconds + 1, 5):
            time.sleep(max(0, start + offset - time.monotonic()))
            points.append(sample())
        first, last = points[0][0], points[-1][0]
        elapsed = (last["timeNS"] - first["timeNS"]) / 1e9
        cpu = [100 * (last[k] - first[k]) / elapsed for k in ("ownCPU", "childCPU")]
        memory = [point["footprintB"] / 2**20 for point, _ in points]
        frames = points[-1][1] - points[0][1]
        print(f"{label} {elapsed:.2f}s, {frames} frames, CPU {cpu[0]:.2f}% + {cpu[1]:.2f}% child"
              f" = {sum(cpu):.2f}%, footprint MiB median {statistics.median(memory):.2f}"
              f" [{min(memory):.2f}, {max(memory):.2f}]", flush=True)
        assert frames >= elapsed * 0.95 and not last["dropped"], "采样间隔或观察不完整"

    try:
        c.wait("qaReady", lambda r: r["lightweight"])
        c.send("metric-disk", "metric-network", "charts-off", "chart-cpu", "chart-memory",
               "mode-light", "background-sky", "palette-glacier", "palette-menu-blossom")
        if background:
            if economy:
                c.send("economy-on")
                c.window(economy=True)
            c.send("minimize")
            c.wait("hide")
            time.sleep(12)
            measure("menu", False)
            c.send("corner-bottomRight", "pin")
            time.sleep(3)
            measure("strip", False)
            c.send("strip-fold")
            time.sleep(3)
            measure("folded", False)
            assert not any(row["event"] == "menuOpened" for row in c.records), "测量期间详情曾打开，请重测"
            c.finish()
            return
        time.sleep(64)  # 测完整的 60 秒历史，避免只测刚启动时的空图。
        measure("window", True)
        c.send("minimize")
        c.wait("hide")
        time.sleep(5)
        measure("hidden", False)
        c.send("charts-off")
        time.sleep(2)
        measure("noCharts", False)
        c.finish()
    finally:
        c.cleanup()
        records.extend(c.records)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=pathlib.Path, default=pathlib.Path(__file__).resolve().parents[1] / "build/Release/PerformanceStatus.app")
    parser.add_argument("--captures", type=pathlib.Path)
    parser.add_argument("--evidence", type=pathlib.Path)
    parser.add_argument("--mode", choices=("real", "fixtures", "child", "settings", "multi", "themes", "charts", "appearance", "placement", "grid", "usage", "background", "both"), default="both")
    parser.add_argument("--seconds", type=int, default=40, help="usage 每个工况的秒数，5 的正整数倍")
    parser.add_argument("--economy", action="store_true", help="后台开销测试启用节能模式")
    args = parser.parse_args()
    if args.economy and args.mode != "background":
        parser.error("--economy 需要 --mode background")
    if args.mode in ("usage", "background") and (args.seconds < 5 or args.seconds % 5):
        parser.error("--seconds 必须为 5 的正整数倍")
    if args.captures:
        args.captures.mkdir(mode=0o700, parents=True, exist_ok=True)
    records = []
    try:
        scenarios = {"real": (real, ()), "fixtures": (injected, ("--fixtures",)), "child": (active_child, ())}
        if args.mode in ("grid", "both"):
            grid_preferences(args.app.resolve(), records)
        if args.mode in ("placement", "both"):
            placement_preferences(args.app.resolve(), records)
        if args.mode in ("usage", "background"):
            measure_usage(args.app.resolve(), records, args.seconds, background=args.mode == "background", economy=args.economy)
        if args.mode in ("appearance", "both"):
            appearance_preferences(args.app.resolve(), records)
        if args.mode in ("charts", "both"):
            chart_preferences(args.app.resolve(), records)
        if args.mode in ("themes", "both"):
            theme_preferences(args.app.resolve(), records)
        if args.mode in ("multi", "both"):
            multi_status(args.app.resolve(), records)
        if args.mode in ("settings", "both"):
            settings(args.app.resolve(), records)
        for name, (action, parameters) in scenarios.items():
            if args.mode not in (name, "both"):
                continue
            subject = Candidate(args.app.resolve(), *parameters)
            try:
                action(subject, args.captures)
            finally:
                subject.cleanup()
                records.extend(subject.records)
    finally:
        if args.evidence:
            args.evidence.write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in records))


if __name__ == "__main__":
    main()
