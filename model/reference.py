"""可执行的 ISA 语义参考模型。

模型只描述一条指令应产生的体系结构状态，不复刻 RTL 的微程序、流水线、
ROB 或 RAM 读延迟。因此它适合做汇编器的结果 oracle，不能用 cycle 数和
板上实现直接比较。
"""
from __future__ import annotations
from dataclasses import dataclass

class CpuFault(RuntimeError):
    """非法指令、越界访问或损坏镜像导致的受控停止。"""

    pass

def signed16(value: int) -> int:
    """将 Python 整数截断并解释为 16 位二进制补码有符号数。"""
    value &= 0xFFFF
    return value - 0x10000 if value & 0x8000 else value

@dataclass(frozen=True)
class CpuResult:
    """程序结束时可观察的体系结构状态快照。"""
    acc: int; mr: int; pc: int; cycles: int; retired: int; halted: bool; fault: str | None

class ReferenceCpu:
    """顺序执行的 16 位累加器 CPU 参考实现。"""
    def __init__(self, profile: str = "course", memory_words: int | None = None):
        """创建空 RAM。高级版预留末尾地址给加载器通信缓冲区。"""
        if profile not in ("course", "advanced"): raise ValueError("profile must be course or advanced")
        self.profile = profile
        self.limit = memory_words or (256 if profile == "course" else 65520)
        self.memory = [0] * self.limit
        self.reset()

    def reset(self, entry_word: int = 0) -> None:
        """清空寄存器和运行统计，PC 指向指定的字地址。"""
        self.acc = self.mr = self.br = self.mbr = self.mar = 0
        self.pc = entry_word; self.cycles = self.retired = 0; self.halted = False; self.fault: str | None = None

    def load_words(self, words: list[int] | tuple[int, ...], entry_word: int = 0) -> None:
        """用镜像覆盖 RAM 并复位。未被镜像覆盖的位置清零。"""
        if len(words) > self.limit: raise CpuFault("image too large")
        self.memory[:] = [0] * self.limit
        self.memory[:len(words)] = [word & 0xFFFF for word in words]
        self.reset(entry_word)

    def _addr(self, address: int) -> int:
        """验证字地址后返回它，集中处理所有越界错误。"""
        if not 0 <= address < self.limit: raise CpuFault(f"memory address {address:#x} invalid")
        return address

    def _read(self, address: int) -> int:
        """读取一个 16 位主存字。"""
        return self.memory[self._addr(address)]

    def _write(self, address: int, value: int) -> None:
        """写入一个 16 位主存字，舍弃 Python 整数的高位。"""
        self.memory[self._addr(address)] = value & 0xFFFF

    def _next_word(self) -> int:
        """取高级版两字指令的第二个字并推进 PC。"""
        if self.pc + 1 >= self.limit: raise CpuFault("second word fetch outside image/RAM")
        self.pc += 1; return self.memory[self.pc]

    def step(self) -> None:
        """执行一条指令，或在发生 ISA 故障时冻结模型。

        ``cycles`` 在此模型中表示已尝试的指令数，不能解释成 FPGA 时钟数。
        """
        if self.halted: return
        try:
            self._addr(self.pc)
            instruction = self.memory[self.pc]; opcode, low = instruction >> 8, instruction & 0xFF
            next_pc = self.pc + 1
            # 高级指令的首字为 opcode<<8，第二字提供完整操作数。
            wide = self.profile == "advanced" and opcode in {0x81,0x82,0x83,0x84,0x85,0x86,0x88,0x8A,0x8B,0x8C,0x90,0x91,0x92,0x93}
            operand = self._next_word() if wide else low
            if wide: next_pc = self.pc + 1
            # 与课程版同义的高级操作码映射到统一语义分支。
            semantic = {0x81:1,0x82:2,0x83:3,0x84:4,0x85:5,0x86:6,0x88:8,0x8A:10,0x8B:11,0x8C:12}.get(opcode, opcode)
            if opcode == 0x90: self.acc = operand
            elif opcode == 0x91: self.acc = self._read(self._read(operand))
            elif opcode == 0x92: self._write(self._read(operand), self.acc)
            elif opcode == 0x93: self._write(operand, self.mr)
            elif semantic == 1: self._write(operand, self.acc)
            elif semantic == 2: self.acc = self._read(operand)
            elif semantic == 3: self.acc = (self.acc + self._read(operand)) & 0xFFFF
            elif semantic == 4: self.acc = (self.acc - self._read(operand)) & 0xFFFF
            elif semantic == 5:
                # 条件跳转按有符号 ACC 判断。
                if signed16(self.acc) >= 0: next_pc = operand
            elif semantic == 6: next_pc = operand
            elif semantic == 7:
                if low != 0: raise CpuFault("HALT low byte must be zero")
                self.halted = True
            elif semantic == 8:
                # 乘法把 32 位有符号积拆分到 ACC 低半和 MR 高半。
                product = signed16(self.acc) * signed16(self._read(operand))
                self.acc, self.mr = product & 0xFFFF, (product >> 16) & 0xFFFF
            elif semantic == 10: self.acc &= self._read(operand)
            elif semantic == 11: self.acc |= self._read(operand)
            elif semantic == 12: self.acc = (~self._read(operand)) & 0xFFFF
            elif semantic == 13:
                if low != 0: raise CpuFault("SHIFTR low byte must be zero")
                self.acc >>= 1
            elif semantic == 14:
                if low != 0: raise CpuFault("SHIFTL low byte must be zero")
                self.acc = (self.acc << 1) & 0xFFFF
            else: raise CpuFault(f"illegal opcode {opcode:#x} at PC {self.pc:#x}")
            self.pc = next_pc
            if self.profile == "course": self.pc &= 0xFF
            elif self.pc >= self.limit and not self.halted: raise CpuFault("PC outside executable RAM")
            self.cycles += 1; self.retired += 1
        except CpuFault as error:
            self.fault = str(error); self.halted = True; self.cycles += 1

    def run(self, max_steps: int = 1_000_000) -> CpuResult:
        """连续执行至 HALT、故障或指令预算耗尽，并返回最终快照。"""
        while not self.halted and self.cycles < max_steps: self.step()
        if not self.halted: self.fault = "step budget exceeded"; self.halted = True
        return CpuResult(self.acc, self.mr, self.pc, self.cycles, self.retired, self.fault is None, self.fault)
