#!/usr/bin/env python3
"""命令行汇编入口。

把源汇编翻译为 UART 加载器可发送的小端 ``.bin``，并同时产生便于
仿真或检查的 ``.mem``、``.coe`` 和镜像清单。真正的编码规则位于
``fpga_cpu_compiler.assembler``，此文件只处理命令行和错误呈现。
"""
from __future__ import annotations
import argparse
from pathlib import Path
import sys
# 支持从仓库根目录或任意当前工作目录直接执行此脚本。
sys.path.insert(0, str(Path(__file__).resolve().parent))
from fpga_cpu_compiler.assembler import AsmError, assemble_file

def main() -> int:
    """解析参数、调用两遍汇编器，并列出已落盘的文件。"""
    p = argparse.ArgumentParser(description="fpga_cpu two-pass assembler")
    p.add_argument("source", type=Path, help="输入 .asm 文件")
    p.add_argument("--profile", choices=("course", "advanced"), default="course",
                   help="选择课程版或高级版指令编码")
    p.add_argument("-o", "--output", type=Path, required=True, help="output stem, without extension")
    args = p.parse_args()
    try:
        outputs = assemble_file(args.source, args.profile).write(args.output)
    except AsmError as error:
        p.error(str(error))
    for kind, path in outputs.items():
        print(f"{kind}: {path}")
    return 0
if __name__ == "__main__":
    raise SystemExit(main())
