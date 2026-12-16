"""课程版和高级版 ISA 的两遍汇编器。

第一遍确定标签与每行占用的机器字数，第二遍将符号引用编码为 16 位字。
输出镜像以小端字节序传输，和 ``image_loader`` 的写 RAM 格式一致。
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import struct
import zlib

# 课程版是单字指令。高字节为操作码，低字节为 8 位地址或保留字段。
COURSE_OPS = {"STORE": 0x01, "LOAD": 0x02, "ADD": 0x03, "SUB": 0x04, "JMPGEZ": 0x05,
              "JMP": 0x06, "HALT": 0x07, "MPY": 0x08, "AND": 0x0A, "OR": 0x0B,
              "NOT": 0x0C, "SHIFTR": 0x0D, "SHIFTL": 0x0E}
# 高级版访存和跳转使用两字格式。第一个字的低字节固定为零，第二字为
# 16 位地址或立即数，因此整幅镜像最多使用 0xFFEF 字。
ADV_OPS = {"STORE16": 0x81, "LOAD16": 0x82, "ADD16": 0x83, "SUB16": 0x84,
           "JMPGEZ16": 0x85, "JMP16": 0x86, "MPY16": 0x88, "AND16": 0x8A,
           "OR16": 0x8B, "NOT16": 0x8C, "LDI": 0x90, "LDIND": 0x91,
           "STIND": 0x92, "STMR": 0x93}


class AsmError(ValueError):
    """源程序语法、符号或目标地址不满足 ISA 约束时抛出的错误。"""
    pass


def _number(value: str, symbols: dict[str, int]) -> int:
    """将标签、整数文本或单字符字面量解析为整数。"""
    value = value.strip()
    if value in symbols:
        return symbols[value]
    try:
        if value.startswith("'") and value.endswith("'") and len(value) == 3:
            return ord(value[1])
        return int(value, 0)
    except ValueError as error:
        raise AsmError(f"unknown label or integer '{value}'") from error


@dataclass(frozen=True)
class _Record:
    """第一遍留下的待编码记录，地址单位为 16 位机器字。"""
    line: int
    address: int
    op: str
    arg: str | None


@dataclass(frozen=True)
class AssembledImage:
    """完成汇编后的内存镜像及其可复现性元数据。"""
    profile: str
    entry_word: int
    words: tuple[int, ...]
    symbols: dict[str, int]
    source_sha256: str

    def binary(self) -> bytes:
        """返回 UART 传输使用的低字节在前的连续字节流。"""
        return b"".join(struct.pack("<H", word) for word in self.words)

    def mem_text(self) -> str:
        """返回每行一个十六进制机器字的仿真初始化文本。"""
        return "\n".join(f"{word:04X}" for word in self.words) + "\n"

    def coe_text(self) -> str:
        """返回 Xilinx COE 存储初始化文件内容。"""
        items = ",\n".join(f"{word:04X}" for word in self.words)
        return "memory_initialization_radix=16;\nmemory_initialization_vector=\n" + items + ";\n"

    def manifest(self, binary_name: str) -> dict:
        """构造与二进制配套的镜像清单，供宿主机做长度和 CRC 校验。"""
        raw = self.binary()
        return {"format_version": 1, "isa_version": "0.1", "profile": self.profile,
                "entry_word": self.entry_word, "segments": [{"word_address": 0, "word_count": len(self.words), "kind": "image"}],
                "total_payload_bytes": len(raw), "payload_crc32": zlib.crc32(raw) & 0xFFFFFFFF,
                "source_sha256": self.source_sha256, "toolchain_version": "fpga_cpu_compiler/0.1",
                "binary": binary_name, "symbols": self.symbols}

    def write(self, output_prefix: Path) -> dict[str, Path]:
        """将一个镜像写为 bin、mem、coe 和 JSON 清单四个文件。"""
        output_prefix.parent.mkdir(parents=True, exist_ok=True)
        bin_path = output_prefix.with_suffix(".bin")
        mem_path = output_prefix.with_suffix(".mem")
        coe_path = output_prefix.with_suffix(".coe")
        manifest_path = output_prefix.with_suffix(".manifest.json")
        bin_path.write_bytes(self.binary())
        mem_path.write_text(self.mem_text(), encoding="ascii")
        coe_path.write_text(self.coe_text(), encoding="ascii")
        manifest_path.write_text(json.dumps(self.manifest(bin_path.name), ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        return {"bin": bin_path, "mem": mem_path, "coe": coe_path, "manifest": manifest_path}


def assemble_text(text: str, profile: str = "course") -> AssembledImage:
    """汇编文本并返回镜像，不触及文件系统。

    允许 ``.org`` 制造地址空洞，空洞会以零补齐，以便 CPU 的字地址和
    标签地址始终相同。``.entry`` 指定下载完成后的执行入口。
    """
    if profile not in ("course", "advanced"):
        raise AsmError("profile must be course or advanced")
    records: list[_Record] = []
    symbols: dict[str, int] = {}
    location = 0
    entry: int | None = None
    # 第一遍只决定布局。此时允许前向标签，因为尚未解析操作数。
    for line_no, original in enumerate(text.splitlines(), 1):
        line = re.split(r"[;#]", original, maxsplit=1)[0].strip()
        if not line:
            continue
        if ":" in line:
            label, line = line.split(":", 1)
            label = label.strip()
            if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", label) or label in symbols:
                raise AsmError(f"line {line_no}: invalid or duplicate label '{label}'")
            symbols[label] = location
            line = line.strip()
            if not line:
                continue
        fields = line.replace(",", " ").split()
        op = fields[0].upper()
        arg = " ".join(fields[1:]) or None
        if op == ".ORG":
            if arg is None: raise AsmError(f"line {line_no}: .org needs an address")
            location = _number(arg, symbols)
            if location < 0: raise AsmError(f"line {line_no}: negative .org")
            continue
        if op == ".ENTRY":
            if arg is None: raise AsmError(f"line {line_no}: .entry needs a label")
            records.append(_Record(line_no, -1, op, arg)); continue
        # 数据字和课程指令各占一字，高级指令固定占两字。
        width = 1 if op == ".WORD" or op in COURSE_OPS else 2 if op in ADV_OPS else 0
        if not width: raise AsmError(f"line {line_no}: unknown mnemonic '{op}'")
        if op in ADV_OPS and profile != "advanced": raise AsmError(f"line {line_no}: {op} requires advanced profile")
        if op in ("HALT", "SHIFTR", "SHIFTL") and arg is None: arg = "0"
        if op != ".WORD" and arg is None: raise AsmError(f"line {line_no}: {op} needs an operand")
        records.append(_Record(line_no, location, op, arg)); location += width
    # 第二遍中所有标签已经可见，开始产生实际机器字。
    words_by_address: dict[int, int] = {}
    for rec in records:
        if rec.op == ".ENTRY":
            entry = _number(rec.arg or "", symbols); continue
        assert rec.arg is not None
        value = _number(rec.arg, symbols)
        if rec.address < 0 or rec.address in words_by_address:
            raise AsmError(f"line {rec.line}: overlapping or invalid address")
        if rec.op == ".WORD":
            if not -0x8000 <= value <= 0xFFFF: raise AsmError(f"line {rec.line}: .word does not fit 16 bits")
            words_by_address[rec.address] = value & 0xFFFF
        elif rec.op in COURSE_OPS:
            if not 0 <= value <= 0xFF: raise AsmError(f"line {rec.line}: course operand outside 8-bit range")
            if rec.op in ("HALT", "SHIFTR", "SHIFTL") and value != 0: raise AsmError(f"line {rec.line}: {rec.op} operand must be zero")
            words_by_address[rec.address] = (COURSE_OPS[rec.op] << 8) | value
        else:
            if not -0x8000 <= value <= 0xFFFF: raise AsmError(f"line {rec.line}: immediate/address outside 16 bits")
            # 高级指令的首字只带操作码，完整操作数放在紧随其后的字。
            words_by_address[rec.address] = ADV_OPS[rec.op] << 8
            words_by_address[rec.address + 1] = value & 0xFFFF
    if not words_by_address: raise AsmError("empty source")
    max_address = max(words_by_address)
    max_allowed = 0xFF if profile == "course" else 0xFFEF
    if max_address > max_allowed: raise AsmError(f"image uses word {max_address:#x}, beyond {profile} limit")
    words = tuple(words_by_address.get(i, 0) for i in range(max_address + 1))
    actual_entry = 0 if entry is None else entry
    if not 0 <= actual_entry <= max_address: raise AsmError("entry is outside image")
    return AssembledImage(profile, actual_entry, words, symbols, hashlib.sha256(text.encode("utf-8")).hexdigest())


def assemble_file(path: Path, profile: str = "course") -> AssembledImage:
    """读取 UTF-8 汇编文件后调用 :func:`assemble_text`。"""
    return assemble_text(path.read_text(encoding="utf-8"), profile)
