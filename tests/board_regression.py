"""已烧写 HX7A75C 高级 CPU 的 UART 回归。

它使用与图形前端相同的主机客户端，覆盖镜像装载、停止、复位、CRC 拒绝、
最大镜像和乱序示例。该脚本需要真实串口，不能替代 RTL 仿真。
"""
from __future__ import annotations

import argparse
from dataclasses import asdict
import json
from pathlib import Path
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / name) for name in ("host", "compiler")]

from fpga_cpu_compiler.assembler import assemble_text
from fpga_cpu_compiler.restricted_cpp import compile_cpp
from fpga_cpu_host.client import FpgaClient, HostError, open_serial

IDLE, ARMED, RUNNING, DONE, FAULT, STOPPED, ERROR = 0, 3, 4, 5, 6, 7, 8
LOOP = "loop: JMP16 loop\n"
REORDER = """LOAD a
MPY b
MPY c
LOAD d
ADD e
HALT
a: .word 2
b: .word 3
c: .word 4
d: .word 7
e: .word 5
"""


def check(actual, expected):
    """用统一错误信息比较板卡返回值，方便报告中定位失败项。"""
    if actual != expected:
        raise AssertionError(f"expected {expected!r}, observed {actual!r}")


def poll(client, allowed, timeout=1):
    """轮询到指定运行状态，运行中超时视为执行未收敛。"""
    deadline = time.monotonic() + timeout
    while True:
        status = client.status()
        if status.state in allowed:
            return status
        if status.state != RUNNING or time.monotonic() >= deadline:
            raise AssertionError(f"expected state in {allowed}, observed {status}")
        time.sleep(0.005)


def upload(client, source):
    """汇编高级指令、通过 UART 装载并读回入口首字作为链路检查。"""
    image = assemble_text(source, "advanced")
    client.load(image.entry_word, image.binary())
    check(client.status().state, ARMED)
    check(client.read_word(image.entry_word), image.words[image.entry_word])
    return image


def run_case(client, source, acc, mr=0, *, state=DONE, retired=None, memory=None):
    """执行一段汇编并检查状态、寄存器、可选退休数和命名内存单元。"""
    image = upload(client, source)
    client.run()
    poll(client, {state})
    status = client.result()
    check((status.state, status.acc, status.mr), (state, acc, mr))
    if retired is not None:
        check(status.retired, retired)
    for label, value in (memory or {}).items():
        check(client.read_word(image.symbols[label]), value)
    result = asdict(status)
    if memory:
        result["verified_memory"] = dict(memory)
    return result


def stop_loop(client):
    """在无限跳转中发 STOP，确认排空后退休计数不倒退。"""
    upload(client, LOOP)
    client.run()
    before = client.status()
    check(before.state, RUNNING)
    client.stop()
    stopped = poll(client, {STOPPED})
    time.sleep(0.01)
    check(client.result(), stopped)
    if stopped.retired < before.retired:
        raise AssertionError("retirement counter went backwards during STOP")
    return asdict(stopped)


def reset_loop(client):
    """在运行时复位，确认外部可观察状态回到 IDLE 初值。"""
    upload(client, LOOP)
    client.run()
    check(client.status().state, RUNNING)
    client.reset()
    status = client.result()
    check((status.state, status.acc, status.cycles, status.retired), (IDLE, 0, 0, 0))
    return asdict(status)


def reject_crc(client):
    """发送传输正确但整镜像 CRC 错误的内容，确认 END_LOAD 拒绝它。"""
    data = bytes.fromhex("00902a000007")
    wrong = bytes.fromhex("00902b000007")
    client.begin_load(0, data)
    client.write_image(wrong)
    try:
        client.end_load()
    except HostError as error:
        if "status=5" not in str(error):
            raise
    else:
        raise AssertionError("board accepted an image with the wrong CRC")
    status = client.status()
    check(status.state, ERROR)
    return asdict(status)


def cases(client):
    """按稳定顺序产出可记录的板上回归项目及其执行闭包。"""
    def example(name):
        return (ROOT / "examples" / name).read_text(encoding="utf-8")

    yield "hello_advanced", lambda: {"profile": client.profile}
    yield "halt", lambda: run_case(client, "HALT", 0, retired=1)
    # PDF 第 8 页的原始示例不执行 LOAD sum，最终答案在主存 A4。
    yield "course_sum", lambda: run_case(
        client, example("course_sum.asm"), 0xFFFF, retired=712,
        memory={"sum": 5050, "temp": 0xFFFF},
    )
    yield "course_logic", lambda: run_case(
        client, "NOT v\nAND mask\nOR msb\nSHIFTR\nSTORE half\nSHIFTL\nJMP end\n"
        ".word 0x0900\nend: HALT\nv: .word 0xff00\nmask: .word 15\n"
        "msb: .word 0x8000\nhalf: .word 0",
        0x800E, retired=8, memory={"half": 0x4007},
    )
    for left, right in ((6, 5), (-6, 5), (-6, -5)):
        product = left * right
        program = (f"LOAD a\nMPY b\nSTORE answer\nHALT\n"
                   f"a: .word {left}\nb: .word {right}\nanswer: .word 0")
        yield f"course_mul_{left}_{right}", lambda code=program, value=product: run_case(
            client, code, value & 0xFFFF, (value >> 16) & 0xFFFF,
            retired=4, memory={"answer": value & 0xFFFF},
        )
    yield "cpp_sum", lambda: run_case(client, compile_cpp(example("sum_1_100.cpp"), "advanced").assembly, 5050)
    yield "multiply", lambda: run_case(client, example("multiply.asm"), 30, retired=3)
    yield "branch_taken", lambda: run_case(client, example("branch.asm"), 1, retired=5)
    yield "branch_not_taken", lambda: run_case(
        client, example("branch.asm").replace("LDI 12", "LDI 3"), 0, retired=5,
    )
    yield "wrap_add_sub", lambda: run_case(client, "LDI 65535\nADD16 two\nSUB16 two\nHALT\ntwo: .word 2", 65535)
    yield "logic_and_shifts", lambda: run_case(
        client, "NOT16 val\nAND16 mask\nOR16 top\nSHIFTR\nSHIFTL\nHALT\n"
        "val: .word 0xff00\nmask: .word 0x000f\ntop: .word 0x8000", 0x800E,
    )
    yield "signed_mr_store", lambda: run_case(
        client, "LDI -300\nMPY16 val\nSTMR high\nHALT\nval: .word 7\nhigh: .word 0",
        0xF7CC, 0xFFFF, memory={"high": 0xFFFF},
    )
    yield "indirect_ram_multiblock", lambda: run_case(
        client, ".org 8\n.entry start\nstart: LDI 0x1234\nSTORE16 direct\nSTIND ptr\n"
        "LDIND ptr\nADD16 direct\nHALT\nptr: .word target\n.org 0x200\n"
        "direct: .word 0\ntarget: .word 0",
        0x2468, memory={"direct": 0x1234, "target": 0x1234},
    )
    yield "reorder_result", lambda: run_case(client, REORDER, 12, retired=6)
    yield "illegal_opcode", lambda: run_case(client, ".word 0xff00", 0, state=FAULT, retired=0)
    yield "extended_reserved_bits", lambda: run_case(client, ".word 0x9001\n.word 1", 0, state=FAULT, retired=0)
    yield "invalid_halt", lambda: run_case(client, ".word 0x0701", 0, state=FAULT, retired=0)
    yield "truncated_ldi", lambda: run_case(client, ".word 0x9000", 0, state=FAULT, retired=0)
    yield "jump_outside_image", lambda: run_case(client, "JMP16 256", 0, state=FAULT)
    yield "crc_rejection", lambda: reject_crc(client)
    yield "reset_while_running", lambda: reset_loop(client)
    for i in range(12):
        yield f"stop_loop_{i + 1:02d}", lambda: stop_loop(client)
    yield "reload_after_stop", lambda: run_case(client, "LDI 42\nHALT", 42, retired=2)
    yield "maximum_image", lambda: run_case(
        client, "LOAD16 last\nHALT\n.org 0xffef\nlast: .word 0xcafe",
        0xCAFE, retired=2, memory={"last": 0xCAFE},
    )


def open_test_port(port):
    """FTDI 在两次采集间可能仍在释放 COM 口。仅重试打开，避免重复执行命令。"""
    for attempt in range(7):
        try:
            return open_serial(port)
        except OSError as error:
            if attempt == 6 or "PermissionError" not in str(error):
                raise
            time.sleep(0.4)


def main():
    """执行完整回归或单项 ILA 捕获刺激，并可将结果写为 JSON。"""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--capture", choices=("uart", "stop", "reorder"))
    args = parser.parse_args()
    records = []
    with open_test_port(args.port) as port:
        client = FpgaClient(port)
        check(client.hello(), 1)
        if args.capture:
            stimulus = {
                "uart": lambda: {"profile": client.profile},
                "stop": lambda: stop_loop(client),
                "reorder": lambda: run_case(client, REORDER, 12, retired=6),
            }[args.capture]
            print(json.dumps(stimulus()))
            return 0
        for name, run in cases(client):
            try:
                observed = run()
            except (AssertionError, OSError, HostError, ValueError) as error:
                records.append({"case": name, "pass": False, "error": str(error)})
                print(f"FAIL {name}: {error}", flush=True)
                if client.session_id:
                    try:
                        client.reset()
                    except (HostError, OSError) as reset_error:
                        print(f"Recovery reset failed: {reset_error}", flush=True)
            else:
                records.append({"case": name, "pass": True, "observed": observed})
                print(f"PASS {name}: {observed}", flush=True)
    passed = sum(record["pass"] for record in records)
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(
            json.dumps({"port": args.port, "passed": passed, "cases": records}, indent=2) + "\n",
            encoding="utf-8",
        )
    print(f"{passed}/{len(records)} passed")
    return 0 if passed == len(records) else 1


if __name__ == "__main__":
    raise SystemExit(main())
