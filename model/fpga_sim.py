#!/usr/bin/env python3
"""以指令语义模型快速运行一个已生成的镜像。

此脚本用于检查编译器和汇编器输出。它没有模拟 RTL 时序、流水线或 UART，
时钟级验证应使用 ``sim/`` 下的 testbench。
"""
from __future__ import annotations
import argparse, json, struct, sys
from pathlib import Path
# 允许从仓库外执行时仍能找到 model 包。
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from model.reference import ReferenceCpu

def main() -> int:
    """读取 manifest 指定的二进制，运行到 HALT 或故障并输出 JSON。"""
    p=argparse.ArgumentParser(description="Run an fpga_cpu .manifest.json with the ISA reference model")
    p.add_argument("manifest", type=Path); args=p.parse_args()
    manifest=json.loads(args.manifest.read_text(encoding="utf-8"))
    # 二进制文件名来自清单，以便镜像整体可以改名或移动。
    raw=args.manifest.with_name(manifest["binary"]).read_bytes()
    if len(raw)%2: p.error("binary is not word aligned")
    words=list(struct.unpack("<"+"H"*(len(raw)//2), raw))
    cpu=ReferenceCpu(manifest["profile"])
    cpu.load_words(words, manifest["entry_word"])
    print(json.dumps(cpu.run().__dict__, indent=2)); return 0
if __name__ == "__main__":
    raise SystemExit(main())
