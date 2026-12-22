#!/usr/bin/env python3
"""FPGA CPU 的命令行装载与调试入口。

运行 ``load`` 后，本文件会把会话号和下一序号按串口保存。随后单独调用
``run``、``status`` 或 ``result`` 也能继续同一板端事务。
"""
from __future__ import annotations
import argparse
import json
from pathlib import Path
import sys
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fpga_cpu_host.client import FpgaClient, HostError, open_serial
from fpga_cpu_host.protocol import Frame


def client_from_args(args: argparse.Namespace) -> FpgaClient:
    """根据统一的串口参数建立协议客户端。"""
    return FpgaClient(open_serial(args.port, args.baud), args.timeout, args.retries)


def session_path(args: argparse.Namespace) -> Path:
    """允许自动化脚本指定会话文件，默认保存在本脚本旁。"""
    return args.session_file or Path(__file__).with_name(".fpga_cpu_sessions.json")


def load_session(args: argparse.Namespace, client: FpgaClient) -> None:
    """恢复指定串口上一条 load 命令建立的会话上下文。"""
    path = session_path(args)
    if not path.exists():
        raise SystemExit("no persisted session for this host command; run `load` first")
    sessions = json.loads(path.read_text(encoding="utf-8"))
    saved = sessions.get(args.port)
    if not saved or not saved.get("session_id"):
        raise SystemExit("no persisted session for this port; run `load` first")
    client.session_id = int(saved["session_id"])
    client.next_seq = int(saved["next_seq"])


def save_session(args: argparse.Namespace, client: FpgaClient) -> None:
    """持久化串口、会话号、序号和 profile，供下一条 CLI 命令使用。"""
    path = session_path(args)
    sessions = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    sessions[args.port] = {"session_id": client.session_id, "next_seq": client.next_seq, "profile": client.profile}
    path.write_text(json.dumps(sessions, indent=2) + "\n", encoding="utf-8")


def main() -> int:
    """解析子命令，校验镜像清单并调度客户端操作。"""
    parser = argparse.ArgumentParser(description="fpga_cpu UART image loader (COBS + CRC-32)")
    parser.add_argument("--port", required=False, help="serial port, e.g. COM5")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--timeout", type=float, default=1.0)
    parser.add_argument("--retries", type=int, default=3)
    parser.add_argument("--session-file", type=Path, help="per-port session state; defaults beside this CLI")
    sub = parser.add_subparsers(dest="cmd", required=True)
    p_load = sub.add_parser("load")
    p_load.add_argument("manifest", type=Path)
    sub.add_parser("status"); sub.add_parser("result"); sub.add_parser("run"); sub.add_parser("stop"); sub.add_parser("reset")
    p_read = sub.add_parser("read-word"); p_read.add_argument("address", type=lambda v: int(v, 0))
    for command in ("debug-run", "step", "instruction-step", "regs", "resume"):
        sub.add_parser(command)
    sub.add_parser("selftest")
    args = parser.parse_args()
    if args.cmd == "selftest":
        # 只覆盖帧编解码，适合在没有板卡和 PySerial 时验证环境。
        vector = Frame(1, 0, 0, b"a\x00b").wire()
        assert Frame.from_wire(vector).payload == b"a\x00b"
        print("host protocol self-test: PASS")
        return 0
    if not args.port:
        parser.error("--port is required except for selftest")
    client = client_from_args(args)
    # 每次连接先协商 bitstream 所选的 CPU 配置，避免错误镜像进入主存。
    profile = client.hello()
    if profile != 0:
        raise HostError("Please program the course CPU bitstream")
    if args.cmd == "load":
        manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
        if manifest["profile"] != {0: "course", 1: "advanced"}.get(profile):
            raise HostError("image profile does not match the programmed bitstream")
        binary = args.manifest.with_name(manifest["binary"]).read_bytes()
        if "payload_crc32" in manifest:
            # 清单的 CRC 是文件保护，BEGIN_LOAD 的 CRC 则由板端保护传输结果。
            expected = manifest["payload_crc32"]
            if isinstance(expected, str):
                expected = int(expected, 0)
            if zlib.crc32(binary) != expected:
                raise HostError("binary CRC does not match the manifest")
        client.load(int(manifest["entry_word"]), binary)
        status = client.status()
        save_session(args, client)
        print(json.dumps({"profile": profile, "status": status.__dict__}, indent=2))
    else:
        load_session(args, client)
        try:
            if args.cmd == "status": print(json.dumps(client.status().__dict__, indent=2))
            elif args.cmd == "result": print(json.dumps(client.result().__dict__, indent=2))
            elif args.cmd == "run": client.run(); print("RUN accepted")
            elif args.cmd == "stop": client.stop(); print("STOP accepted")
            elif args.cmd == "reset": client.reset(); print("RESET accepted")
            elif args.cmd == "debug-run": client.debug_run(); print("Debug paused")
            elif args.cmd == "step": print(json.dumps(client.debug_snapshot(step=True), indent=2))
            elif args.cmd == "instruction-step": print(json.dumps(client.debug_snapshot(instruction=True), indent=2))
            elif args.cmd == "regs": print(json.dumps(client.debug_snapshot(), indent=2))
            elif args.cmd == "resume": client.debug_resume(); print("Continuous run resumed")
            elif args.cmd == "read-word": print(f"0x{client.read_word(args.address):04X}")
        finally:
            save_session(args, client)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (HostError, OSError, ValueError, KeyError) as error:
        raise SystemExit(f"fpga-host: {error}") from error
