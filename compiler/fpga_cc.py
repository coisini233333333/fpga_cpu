#!/usr/bin/env python3
"""受限 C++ 前端的命令行入口。

输入以 ``fpga_main`` 为入口的教学子集 C++。输出先保留可审阅的汇编，
再调用同一套汇编器生成可由上位机下载的镜像。
"""
from __future__ import annotations
import argparse
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
from fpga_cpu_compiler.restricted_cpp import CompileError, compile_cpp
from fpga_cpu_compiler.assembler import AsmError, assemble_text


def main() -> int:
    """编译源码，写出中间汇编和四种镜像格式。"""
    parser = argparse.ArgumentParser(
        description="Compile the fpga_cpu restricted C++ teaching subset")
    parser.add_argument("source", type=Path, help="输入 C++ 源文件")
    parser.add_argument("--profile", choices=("course", "advanced"), default="course",
                        help="目标 CPU 配置")
    parser.add_argument("-o", "--output", type=Path, required=True,
                        help="输出前缀，不带扩展名")
    args = parser.parse_args()
    try:
        # 汇编也保存下来，便于把高级语言语句与最终机器字逐行对照。
        output = compile_cpp(args.source.read_text(encoding="utf-8"), args.profile)
        assembly_path = args.output.with_suffix(".asm")
        assembly_path.write_text(output.assembly, encoding="utf-8")
        assemble_text(output.assembly, args.profile).write(args.output)
    except (CompileError, AsmError) as error:
        parser.error(str(error))
    print(f"asm: {assembly_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
