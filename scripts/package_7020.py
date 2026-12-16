"""打包 Navigator 交付物，并拒绝任何源文件已变化的陈旧位流。"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import subprocess
import sys
from zipfile import ZIP_DEFLATED, ZipFile


ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"


def digest(path: Path) -> str:
    """返回文件内容的 SHA-256 小写十六进制摘要。"""
    return hashlib.sha256(path.read_bytes()).hexdigest().lower()


def artifact_files(profile: str) -> list[Path]:
    """验证指定内核对应的位流与构建清单，返回待归档的构建产物。"""
    folder = BUILD / "navigator7020" / profile
    manifest = json.loads((folder / "manifest.json").read_text(encoding="utf-8-sig"))
    bit = folder / f"fpga_cpu_{profile}_navigator7020.bit"
    if manifest["profile"] != profile or manifest["part"] != "xc7z020clg400-2":
        raise ValueError(f"Wrong manifest for {profile}")
    if digest(bit) != manifest["bitstream_sha256"].lower():
        raise ValueError(f"Bitstream digest mismatch for {profile}")
    for path, checksum in manifest["source_sha256"].items():
        if digest(ROOT / path) != checksum.lower():
            raise ValueError(f"Stale {profile} bitstream: {path} changed after build")
    return [
        bit,
        *(folder / name for name in ("manifest.json", "timing.rpt", "utilization.rpt", "drc.rpt", "cdc.rpt")),
    ]


def main() -> None:
    """编译演示镜像，归档可复现实验所需源代码、报告和已验证产物。"""
    artifacts = {profile: artifact_files(profile) for profile in ("course", "advanced")}
    demos = BUILD / "deployment_examples"
    for profile in artifacts:
        folder = demos / profile
        folder.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            [sys.executable, str(ROOT / "compiler/fpga_cc.py"), str(ROOT / "examples/sum_1_100.cpp"),
             "--profile", profile, "-o", str(folder / "sum")],
            check=True,
        )
    output = BUILD / "fpga_cpu_navigator7020.zip"
    # 归档仅选择源文件类型，排除仿真缓存和 Python 字节码。
    with ZipFile(output, "w", ZIP_DEFLATED) as archive:
        archive.write(ROOT / "README.md", "README.md")
        for name in ("docs", "compiler", "model", "host", "examples", "rtl", "boards", "scripts", "sim", "tests"):
            for file in sorted((ROOT / name).rglob("*")):
                if (
                    file.is_file()
                    and not {"__pycache__", "xsim.dir"}.intersection(file.parts)
                    and file.suffix in {".md", ".py", ".txt", ".asm", ".cpp", ".v", ".sv", ".xdc", ".tcl", ".ps1"}
                    and not file.name.startswith(".")
                    and file.name != "dfx_runtime.txt"
                ):
                    archive.write(file, file.relative_to(ROOT).as_posix())
        for profile, files in artifacts.items():
            for file in files:
                archive.write(file, f"bitstreams/{profile}/{file.name}")
            for file in sorted((demos / profile).glob("sum.*")):
                archive.write(file, f"demo_images/{profile}/{file.name}")
    with ZipFile(output) as archive:
        corrupt = archive.testzip()
        if corrupt:
            raise ValueError(f"Corrupt ZIP member: {corrupt}")
    print(f"{output}\nSHA256 {digest(output)}")


if __name__ == "__main__":
    main()
