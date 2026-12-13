#!/usr/bin/python3 -I
"""Sample macOS disk counters and capture bounded fs_usage summaries during bursts."""

import argparse
import collections
import concurrent.futures
import ctypes
import datetime
import http.client
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse


MB = 1_000_000
STOP = threading.Event()
FS_EVENT = re.compile(
    r"^\s*(\d\d:\d\d:\d\d\.\d+)\s+(WrData|WrMeta|PgOut)(?:\[[^\]]*\])?"
    r"\s+(.*?)\s+\d+\.\d+(?:\s+W)?\s+(.+?)\s*$"
)
DEVICE = re.compile(r"/dev/(disk\d+(?:s\d+)*)\b")
BYTE_COUNT = re.compile(r"\bB=(0x[0-9a-fA-F]+|\d+)\b")


class Usage(ctypes.Structure):
    # Darwin rusage_info_v2, including the process start time at word 8.
    _fields_ = [
        ("uuid", ctypes.c_ubyte * 16),
        ("fields", ctypes.c_uint64 * 16),
        ("read", ctypes.c_uint64),
        ("write", ctypes.c_uint64),
    ]


def run(command):
    return subprocess.check_output(command, timeout=5, stderr=subprocess.DEVNULL)


def host_processes():
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    get_usage = libproc.proc_pid_rusage
    get_usage.argtypes = (ctypes.c_int, ctypes.c_int, ctypes.c_void_p)
    get_usage.restype = ctypes.c_int
    names = {0: "kernel_task"}
    for line in run(["/bin/ps", "-axo", "pid=,comm="]).decode(errors="replace").splitlines():
        pid, name = line.split(None, 1)
        names[int(pid)] = os.path.basename(name)
    result = {}
    for pid, name in names.items():
        usage = Usage()
        if get_usage(pid, 2, ctypes.byref(usage)) == 0:
            result[(pid, usage.fields[8], name)] = (usage.read, usage.write)
    return result


def disk_counters(device):
    entries = plistlib.loads(run([
        "/usr/sbin/ioreg", "-a", "-p", "IOService", "-r", "-c", "IOBlockStorageDriver",
        "-d", "2", "-l",
    ]))
    for entry in entries:
        children = entry.get("IORegistryEntryChildren", [])
        if any(child.get("BSD Name") == device for child in children):
            stats = entry.get("Statistics", {})
            return stats.get("Bytes (Read)"), stats.get("Bytes (Write)")
    return None, None


def swapouts():
    output = run(["/usr/bin/vm_stat"]).decode(errors="replace")
    match = re.search(r"^Swapouts:\s+(\d+)\.", output, re.M)
    return int(match[1]) if match else None


class DockerSocket(http.client.HTTPConnection):
    def __init__(self, path):
        super().__init__("localhost", timeout=2)
        self.path = str(path)

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.path)


def docker_get(path, endpoint):
    connection = DockerSocket(path)
    try:
        connection.request("GET", endpoint)
        response = connection.getresponse()
        if response.status != 200:
            raise RuntimeError(f"Docker HTTP {response.status}")
        return response.read()
    finally:
        connection.close()


def container_stats(path, row):
    ident = row["Id"]
    name = (row.get("Names") or [ident[:12]])[0].lstrip("/")
    info = json.loads(docker_get(path, f"/containers/{ident}/stats?stream=false&one-shot=true"))
    block_io = info.get("blkio_stats") or {}
    writes = sum(item["value"] for item in block_io.get("io_service_bytes_recursive") or []
                 if item["op"].lower() == "write")
    return ident, (name, row.get("Image"), row.get("Created", 0), writes)


DOCKER_ERRORS = (OSError, ValueError, KeyError, RuntimeError, http.client.HTTPException)


def docker_snapshot(path, since, until, pool):
    if not path or not path.is_socket():
        return None, [], 0, "socket_unavailable"
    containers = {}
    stats_errors = 0
    try:
        listing = json.loads(docker_get(path, "/containers/json"))
    except DOCKER_ERRORS as exc:
        return None, [], 0, type(exc).__name__
    for future in concurrent.futures.as_completed(
        [pool.submit(container_stats, path, row) for row in listing]
    ):
        try:
            ident, value = future.result()
            containers[ident] = value
        except DOCKER_ERRORS:
            stats_errors += 1
    if since >= until:
        return containers, [], stats_errors, None
    query = urllib.parse.urlencode({
        "since": since, "until": until,
        "filters": json.dumps({
            "type": ["container", "image", "volume"],
            "event": ["create", "start", "die", "destroy", "restart", "oom",
                      "pull", "load", "tag", "mount", "unmount"],
        }),
    })
    events = []
    try:
        response = docker_get(path, "/events?" + query)
        for line in response.splitlines():
            item = json.loads(line)
            actor = item.get("Actor") or {}
            attrs = actor.get("Attributes") or {}
            events.append({
                "time_ns": item.get("timeNano", 0), "type": item.get("Type"),
                "action": item.get("Action"), "id": (actor.get("ID") or "")[:12],
                "name": attrs.get("name"), "image": attrs.get("image"),
            })
    except DOCKER_ERRORS as exc:
        return containers, events, stats_errors, type(exc).__name__
    return containers, events, stats_errors, None


def timestamp():
    return datetime.datetime.now().astimezone().isoformat(timespec="milliseconds")


def trace_summary(seconds, trigger):
    started = timestamp()
    by_process, by_path = collections.Counter(), collections.Counter()
    warnings = []
    observed, unmatched = 0, 0
    command = ["/usr/bin/fs_usage", "-w", "-f", "diskio", "-t", str(seconds)]
    status = None
    try:
        with subprocess.Popen(
            command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding="utf-8", errors="replace", start_new_session=True,
            env={**os.environ, "LC_ALL": "C"},
        ) as child:
            for line in child.stdout:
                match = FS_EVENT.match(line)
                if not match:
                    if (not re.match(r"^\s*\d\d:\d\d:\d\d", line)
                            or re.search(r"\b(?:lost|dropped)\b", line, re.I)) and len(warnings) < 8:
                        warnings.append(line.strip()[:300])
                    continue
                _, operation, fields, thread = match.groups()
                dev = DEVICE.search(fields)
                count = BYTE_COUNT.search(fields)
                if not dev or not count:
                    unmatched += 1
                    continue
                process = re.sub(r"\.\d+$", "", thread)
                path = fields[dev.end():].strip()
                n = int(count[1], 16 if count[1].startswith("0x") else 10)
                by_process[(process, dev[1], operation)] += n
                if path:
                    by_path[(process, dev[1], operation, path)] += n
                observed += 1
            status = child.wait()
    except OSError as exc:
        warnings.append(str(exc))
    return {
        "type": "trace", "started": started, "ended": timestamp(), "trigger": trigger,
        "exit": status, "events": observed, "unmatched": unmatched, "warnings": warnings,
        "processes": [
            {"process": p, "device": d, "operation": o, "bytes": n}
            for (p, d, o), n in by_process.most_common(40)
        ],
        "paths": [
            {"process": p, "device": d, "operation": o, "path": path, "bytes": n}
            for (p, d, o, path), n in by_path.most_common(30)
        ],
    }


def output_log(account):
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    directory = Path(tempfile.mkdtemp(prefix=f"disk-io-{stamp}-", dir=Path.cwd()))
    folder_fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        log_fd = os.open("samples.jsonl", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600,
                         dir_fd=folder_fd)
        try:
            # After handing ownership back, keep writing through the original descriptor.
            os.fchown(log_fd, account.pw_uid, account.pw_gid)
            os.fchown(folder_fd, account.pw_uid, account.pw_gid)
            return directory, os.fdopen(log_fd, "w", encoding="utf-8", buffering=1)
        except BaseException:
            os.close(log_fd)
            raise
    finally:
        os.close(folder_fd)


def emit(output, row):
    print(json.dumps(row, ensure_ascii=False, separators=(",", ":")), file=output)


def change(before, now):
    if before is None or now is None or now < before:
        return None
    return now - before


def proc_changes(before, now):
    return sorted(
        ((counts[1] - before[key][1], key[0], key[2])
         for key, counts in now.items() if key in before and counts[1] > before[key][1]),
        reverse=True,
    )


def sample_value(name, reader, fallback, errors):
    try:
        return reader()
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        errors.append(f"{name}:{type(exc).__name__}")
        return fallback


def read_write_monitor(args, output, docker_path):
    start = time.time()
    deadline = start + args.duration
    previous_time = None
    previous_disk = (None, None)
    previous_procs = {}
    previous_swap = None
    previous_containers = {}
    seen_events = set()
    trace = None
    next_trace = start
    since = int(start) - 1
    fs_start = args.trace_now

    emit(output, {
        "type": "start", "time": timestamp(), "device": args.device,
        "interval_seconds": args.interval, "duration_seconds": args.duration,
        "kernel_threshold_mb_s": args.kernel_rate, "disk_threshold_mb_s": args.disk_rate,
        "trace_seconds": args.trace_seconds, "trace_cooldown_seconds": args.cooldown,
    })

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool, \
            concurrent.futures.ThreadPoolExecutor(max_workers=1) as tracer:
        try:
            while not STOP.is_set():
                tick = time.time()
                if trace is not None and trace.done():
                    emit(output, trace.result())
                    trace = None
                if fs_start:
                    trace = tracer.submit(trace_summary, min(args.trace_seconds, args.duration),
                                          ["manual_start"])
                    next_trace = tick + args.trace_seconds + args.cooldown
                    fs_start = False

                errors = []
                disk = sample_value("disk", lambda: disk_counters(args.device), (None, None), errors)
                processes = sample_value("process", host_processes, {}, errors)
                swap = sample_value("swap", swapouts, None, errors)

                kernel = next((counts for key, counts in processes.items() if key[0] == 0),
                              (None, None))
                prior_kernel = next((counts for key, counts in previous_procs.items()
                                     if key[0] == 0), (None, None))
                elapsed = tick - previous_time if previous_time is not None else None
                host_delta = proc_changes(previous_procs, processes)
                disk_write = change(previous_disk[1], disk[1])
                kernel_write = change(prior_kernel[1], kernel[1])
                reasons = []
                if elapsed and elapsed <= args.interval * 3:
                    if args.kernel_rate and kernel_write is not None and kernel_write / elapsed >= args.kernel_rate * MB:
                        reasons.append("kernel_write_rate")
                    if args.disk_rate and disk_write is not None and disk_write / elapsed >= args.disk_rate * MB:
                        reasons.append("disk_write_rate")
                remaining_seconds = int(deadline - time.time())
                if reasons and trace is None and tick >= next_trace and remaining_seconds > 0:
                    trace = tracer.submit(trace_summary, min(args.trace_seconds, remaining_seconds), reasons)
                    next_trace = tick + args.trace_seconds + args.cooldown

                containers, events, failed_stats, docker_error = docker_snapshot(
                    docker_path, since, int(tick), pool,
                )
                if not docker_error:
                    since = int(tick)
                elif docker_error == "socket_unavailable":
                    since = int(tick)
                recent_events = []
                for event in events:
                    ident = (event["time_ns"], event["id"], event["action"])
                    if ident not in seen_events:
                        seen_events.add(ident)
                        recent_events.append(event)
                seen_events = {event for event in seen_events if event[0] >= (since - 1) * 10**9}
                container_deltas = []
                for ident, (name, image, created, count) in (containers or {}).items():
                    before = previous_containers.get(ident)
                    is_new = before is None and previous_time is not None and created >= int(previous_time)
                    amount = count if is_new else change(before[3] if before else None, count)
                    if amount or is_new:
                        container_deltas.append({
                            "id": ident[:12], "name": name, "image": image,
                            "write_bytes": amount, "new": is_new,
                        })

                emit(output, {
                    "type": "sample", "time": datetime.datetime.fromtimestamp(tick).astimezone().isoformat(timespec="milliseconds"),
                    "seconds": round(elapsed, 3) if elapsed is not None else None,
                    "disk_read_bytes": change(previous_disk[0], disk[0]), "disk_write_bytes": disk_write,
                    "kernel_read_bytes": change(prior_kernel[0], kernel[0]), "kernel_write_bytes": kernel_write,
                    "kernel_write_total": kernel[1], "swapouts": change(previous_swap, swap),
                    "top_writers": [{"pid": pid, "process": name, "bytes": amount}
                                    for amount, pid, name in host_delta[:15]],
                    "orbstack_write_bytes": sum(amount for amount, _, name in host_delta if name == "OrbStack Helper")
                    if any(key in previous_procs and key[2] == "OrbStack Helper" for key in processes) else None,
                    "containers": container_deltas, "docker_events": recent_events,
                    "docker_status": docker_error if docker_path else "disabled",
                    "docker_stats_errors": failed_stats, "errors": errors,
                })
                previous_time, previous_disk, previous_procs, previous_swap = tick, disk, processes, swap
                previous_containers = containers or {}
                if tick >= deadline:
                    break
                STOP.wait(max(0, min(tick + args.interval, deadline) - time.time()))
        finally:
            if trace is not None:
                emit(output, trace.result())
            emit(output, {"type": "end", "time": timestamp(), "interrupted": STOP.is_set()})


def arguments():
    parser = argparse.ArgumentParser(description="在当前目录创建采样记录。所有大小阈值使用十进制 MB/s。")
    parser.add_argument("--duration", type=int, default=86400, help="监控秒数，默认 86400（24 小时）")
    parser.add_argument("--interval", type=int, default=5, help="采样间隔秒数，默认 5")
    parser.add_argument("--kernel-rate", type=float, default=5, help="内核抓取阈值，默认 5，0 禁用")
    parser.add_argument("--disk-rate", type=float, default=25, help="磁盘抓取阈值，默认 25，0 禁用")
    parser.add_argument("--trace-seconds", type=int, default=15, help="每次短跟踪秒数，默认 15（1–60）")
    parser.add_argument("--cooldown", type=int, default=60, help="两次短跟踪之间的最少空闲秒数，默认 60")
    parser.add_argument("--trace-now", action="store_true", help="启动时立刻抓取一次")
    parser.add_argument("--device", default="disk0", help="内置 SSD 的 BSD 名称，默认 disk0")
    parser.add_argument("--docker-socket", type=Path, help="OrbStack Docker socket 的绝对路径")
    parser.add_argument("--no-docker", action="store_true", help="只采集 macOS 侧数据")
    args = parser.parse_args()
    if args.duration < 1 or args.interval < 1 or args.cooldown < 0 or not 1 <= args.trace_seconds <= 60:
        parser.error("监控时长和采样间隔必须大于零，冷却期不能为负，短跟踪须为 1–60 秒")
    if not (0 <= args.kernel_rate < float("inf") and 0 <= args.disk_rate < float("inf")):
        parser.error("速率阈值必须为有限的非负数")
    if not re.fullmatch(r"disk\d+", args.device):
        parser.error("--device 需要物理磁盘名称，例如 disk0")
    if args.docker_socket is not None and not args.docker_socket.is_absolute():
        parser.error("--docker-socket 需要绝对路径")
    return args


def main():
    args = arguments()
    if sys.platform != "darwin" or os.geteuid() != 0:
        sys.exit("请在 macOS 上使用 sudo 运行此脚本。")
    sudo_uid = os.environ.get("SUDO_UID", "0")
    account = pwd.getpwuid(int(sudo_uid))
    docker_path = None
    if not args.no_docker:
        docker_path = args.docker_socket or Path(account.pw_dir) / ".orbstack/run/docker.sock"
    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, lambda *_: STOP.set())
    directory, output = output_log(account)
    print(f"正在监控，记录写入 {directory / 'samples.jsonl'}", flush=True)
    print("按 Ctrl+C 可停止。若有短跟踪正在运行，会等它结束后写入汇总。", flush=True)
    with output:
        read_write_monitor(args, output, docker_path)
    print(f"监控已结束，结果在 {directory}", flush=True)


if __name__ == "__main__":
    main()

