#!/usr/bin/env python3
"""Generate deterministic ISA-level differential fixtures for XSim.

The generated SystemVerilog include files deliberately contain no golden RTL
timing.  Every expected architectural state and data-memory word is evaluated
by :class:`model.reference.ReferenceCpu`, then consumed by
``sim/tb_differential.sv`` through the public CPU RAM-port contract.

Run from the repository root before compiling the differential testbench:

    python tests/generate_cpu_vectors.py --seed 0x7020

The corpus is deterministic for a supplied seed.  It contains only legal,
forward-terminating programs, so a timeout is a hardware-progress failure and
not an intentionally generated architectural fault.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
from pathlib import Path
import random
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from model.reference import ReferenceCpu  # noqa: E402


# 程序放在低地址，测试数据固定放在 0x80..0xFF。这个分区既避开课程版
# 256 字地址空间的边界，也使高级版无需清空完整 64K RAM。
DATA_BASE = 0x80
DATA_WORDS = 0x80
DATA_LAST = DATA_BASE + DATA_WORDS - 1
DATA_SOURCES = tuple(range(DATA_BASE, DATA_BASE + 0x30))
DATA_STORES = tuple(range(DATA_BASE + 0x40, DATA_BASE + 0x70))
POINTER_SLOTS = tuple(range(DATA_BASE + 0x70, DATA_BASE + 0x78))


@dataclass
class Case:
    """一个可独立执行的镜像，以及参考机执行完成后的可观察状态。"""
    words: list[int]
    data: dict[int, int]
    expected_acc: int
    expected_mr: int
    expected_pc: int
    expected_retired: int
    expected_data: list[int]


def encode_legacy(opcode: int, argument: int = 0) -> list[int]:
    """返回一字的课程兼容指令，操作数占低 8 位。"""
    assert 0 <= argument <= 0xFF
    return [(opcode << 8) | argument]


def encode_advanced(opcode: int, argument: int, wide: bool) -> list[int]:
    """按需选择兼容一字编码或高级 CPU 的两字扩展地址编码。"""
    if wide:
        wide_op = {
            0x01: 0x81, 0x02: 0x82, 0x03: 0x83, 0x04: 0x84,
            0x05: 0x85, 0x06: 0x86, 0x08: 0x88, 0x0A: 0x8A,
            0x0B: 0x8B, 0x0C: 0x8C,
        }[opcode]
        return [wide_op << 8, argument & 0xFFFF]
    return encode_legacy(opcode, argument)


def seed_data(rng: random.Random) -> dict[int, int]:
    """Mix edge values with random words to exercise signed and bit logic."""
    edge_values = [0x0000, 0x0001, 0x0002, 0x7FFF, 0x8000, 0x8001, 0xFFFF,
                   0xFFFE, 0x00F0, 0x0F0F]
    data: dict[int, int] = {}
    for index, address in enumerate(DATA_SOURCES):
        data[address] = edge_values[index] if index < len(edge_values) else rng.randrange(0x10000)
    for address in DATA_STORES:
        data[address] = rng.randrange(0x10000)
    for slot in POINTER_SLOTS:
        data[slot] = rng.choice(DATA_STORES)
    return data


def choose_addr(rng: random.Random, addresses: tuple[int, ...]) -> int:
    """集中随机地址选择，便于保持源区、写回区和指针区互不重叠。"""
    return rng.choice(addresses)


def append_course_operation(words: list[int], op: str, rng: random.Random) -> None:
    """向课程版程序追加一项合法操作，分支均跳向前方以确保会结束。"""
    source = choose_addr(rng, DATA_SOURCES)
    if op == "store":
        words += encode_legacy(0x01, choose_addr(rng, DATA_STORES))
    elif op == "load":
        words += encode_legacy(0x02, source)
    elif op == "add":
        words += encode_legacy(0x03, source)
    elif op == "sub":
        words += encode_legacy(0x04, source)
    elif op == "mpy":
        words += encode_legacy(0x08, source)
    elif op == "and":
        words += encode_legacy(0x0A, source)
    elif op == "or":
        words += encode_legacy(0x0B, source)
    elif op == "not":
        words += encode_legacy(0x0C, source)
    elif op == "shr":
        words += encode_legacy(0x0D)
    elif op == "shl":
        words += encode_legacy(0x0E)
    elif op == "br":
        # A forward target conditionally skips a legal shift instruction.
        words += encode_legacy(0x05, len(words) + 2)
        words += encode_legacy(0x0E)
    elif op == "jmp":
        # An unconditional forward jump similarly skips one legal operation.
        words += encode_legacy(0x06, len(words) + 2)
        words += encode_legacy(0x0D)
    else:
        raise AssertionError(op)


def append_advanced_operation(words: list[int], data: dict[int, int], op: str,
                              rng: random.Random) -> None:
    """向高级版程序追加操作，也覆盖宽指令、间接寻址和 MR 存储。"""
    source = choose_addr(rng, DATA_SOURCES)
    # Include both 8-bit legacy encoding and 2-word encoding for common ops.
    wide = rng.choice((False, True))
    if op == "store":
        words += encode_advanced(0x01, choose_addr(rng, DATA_STORES), wide)
    elif op == "load":
        words += encode_advanced(0x02, source, wide)
    elif op == "add":
        words += encode_advanced(0x03, source, wide)
    elif op == "sub":
        words += encode_advanced(0x04, source, wide)
    elif op == "mpy":
        words += encode_advanced(0x08, source, wide)
    elif op == "and":
        words += encode_advanced(0x0A, source, wide)
    elif op == "or":
        words += encode_advanced(0x0B, source, wide)
    elif op == "not":
        words += encode_advanced(0x0C, source, wide)
    elif op == "shr":
        words += encode_legacy(0x0D)
    elif op == "shl":
        words += encode_legacy(0x0E)
    elif op == "ldi":
        words += [0x9000, rng.randrange(0x10000)]
    elif op == "ldind":
        pointer = choose_addr(rng, POINTER_SLOTS)
        data[pointer] = choose_addr(rng, DATA_SOURCES)
        words += [0x9100, pointer]
    elif op == "stind":
        pointer = choose_addr(rng, POINTER_SLOTS)
        data[pointer] = choose_addr(rng, DATA_STORES)
        words += [0x9200, pointer]
    elif op == "stmr":
        words += [0x9300, choose_addr(rng, DATA_STORES)]
    elif op in ("br", "jmp"):
        legacy_op = 0x05 if op == "br" else 0x06
        wide = rng.choice((False, True))
        skip_words = 1  # skipped instruction is a one-word SHL/SHR.
        if wide:
            # The target is after this 2-word branch plus the skipped op.
            target = len(words) + 3
        else:
            target = len(words) + 2
        words += encode_advanced(legacy_op, target, wide)
        words += encode_legacy(0x0E if op == "br" else 0x0D)
    else:
        raise AssertionError(op)


def make_case(profile: str, index: int, rng: random.Random) -> Case:
    """生成一个程序并让参考解释器给出该程序的唯一黄金结果。"""
    data = seed_data(rng)
    words: list[int] = []
    # First instruction establishes a defined ACC.  Subsequent instructions
    # are randomized but the rotating prefix guarantees corpus-wide coverage.
    if profile == "course":
        words += encode_legacy(0x02, choose_addr(rng, DATA_SOURCES))
        operations = ["store", "load", "add", "sub", "mpy", "and", "or",
                      "not", "shr", "shl", "br", "jmp"]
        count = rng.randrange(5, 11)
        for offset in range(count):
            append_course_operation(words, operations[(index + offset) % len(operations)], rng)
    else:
        # An LDI first gives the wide-immediate path a deterministic use; a
        # later LOAD is present in the operation rotation to restore data flow.
        words += [0x9000, rng.randrange(0x10000)]
        operations = ["store", "load", "add", "sub", "mpy", "and", "or",
                      "not", "shr", "shl", "ldi", "ldind", "stind", "stmr",
                      "br", "jmp"]
        count = rng.randrange(7, 14)
        for offset in range(count):
            append_advanced_operation(words, data, operations[(index + offset) % len(operations)], rng)

    words += encode_legacy(0x07)
    if len(words) >= DATA_BASE:
        raise AssertionError("generated program overlaps data window")

    model = ReferenceCpu(profile)
    initial = [0] * model.limit
    initial[:len(words)] = words
    for address, value in data.items():
        initial[address] = value
    model.load_words(initial)
    result = model.run(max_steps=512)
    if result.fault is not None or not result.halted:
        raise AssertionError(f"generator emitted bad {profile} case {index}: {result.fault}")
    return Case(
        words=words,
        data=data,
        expected_acc=result.acc,
        expected_mr=result.mr,
        expected_pc=result.pc,
        expected_retired=result.retired,
        expected_data=[model.memory[address] for address in range(DATA_BASE, DATA_LAST + 1)],
    )


def emit_sv(profile: str, cases: list[Case], destination: Path) -> None:
    """把 Python 生成的初始状态和黄金状态写成测试平台可 include 的 SV task。"""
    lines = [
        "// Generated by tests/generate_cpu_vectors.py; do not edit.",
        f"localparam integer GENERATED_CASES = {len(cases)};",
        "task automatic setup_generated_case(input integer case_id);",
        "    begin",
        "        clear_memories();",
        "        for (data_index = 0; data_index < DATA_WORDS; data_index = data_index + 1)",
        "            expected_data[data_index] = 16'h0000;",
        "        expected_acc = 16'h0000; expected_mr = 16'h0000;",
        "        expected_pc = 16'h0000; expected_retired = 32'd0;",
        "        image_words = 16'd0;",
        "        case (case_id)",
    ]
    for case_id, case in enumerate(cases):
        lines.append(f"            {case_id}: begin")
        lines.append(f"                image_words = 16'd{len(case.words)};")
        lines.append(f"                expected_acc = 16'h{case.expected_acc:04x};")
        lines.append(f"                expected_mr = 16'h{case.expected_mr:04x};")
        lines.append(f"                expected_pc = 16'h{case.expected_pc:04x};")
        lines.append(f"                expected_retired = 32'd{case.expected_retired};")
        for address, word in enumerate(case.words):
            if profile == "course":
                lines.append(f"                mem[16'h{address:04x}] = 16'h{word:04x};")
            else:
                lines.append(f"                imem[16'h{address:04x}] = 16'h{word:04x};")
        for address, word in sorted(case.data.items()):
            if profile == "course":
                lines.append(f"                mem[16'h{address:04x}] = 16'h{word:04x};")
            else:
                lines.append(f"                dmem[16'h{address:04x}] = 16'h{word:04x};")
        for offset, word in enumerate(case.expected_data):
            if word:
                lines.append(f"                expected_data[{offset}] = 16'h{word:04x};")
        lines.append("            end")
    lines += [
        "            default: $fatal(1, \"unknown generated case %0d\", case_id);",
        "        endcase",
        "    end",
        "endtask",
        "",
    ]
    destination.write_text("\n".join(lines), encoding="utf-8")


def main() -> int:
    """解析可复现参数，并为两个 CPU 配置生成互不混用的向量文件。"""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=lambda value: int(value, 0), default=0x7020)
    parser.add_argument("--course-cases", type=int, default=48)
    parser.add_argument("--advanced-cases", type=int, default=64)
    parser.add_argument("--output-dir", type=Path,
                        default=ROOT / "build" / "differential_vectors")
    args = parser.parse_args()
    if args.course_cases <= 0 or args.advanced_cases <= 0:
        parser.error("case counts must be positive")
    args.output_dir.mkdir(parents=True, exist_ok=True)
    for profile, count, salt in (("course", args.course_cases, 0xC0A5E),
                                 ("advanced", args.advanced_cases, 0xAD0A6)):
        rng = random.Random(args.seed ^ salt)
        cases = [make_case(profile, index, rng) for index in range(count)]
        output = args.output_dir / f"differential_{profile}.svh"
        emit_sv(profile, cases, output)
        print(f"{profile}: {len(cases)} cases -> {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
