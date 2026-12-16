from __future__ import annotations
import sys, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
sys.path[:0]=[str(ROOT/"compiler"),str(ROOT)]
from fpga_cpu_compiler.restricted_cpp import CompileError, compile_cpp
from fpga_cpu_compiler.assembler import assemble_text
from model.reference import ReferenceCpu

class CompilerTests(unittest.TestCase):
 # 编译测试采用“受限 C++ -> 汇编 -> 参考 CPU”的闭环，失败时可区分
 # 语法/代码生成问题与 RTL 仿真问题。
 def run_source(self,source):
  generated=compile_cpp(source,"course"); image=assemble_text(generated.assembly,"course")
  cpu=ReferenceCpu();cpu.load_words(image.words,image.entry_word);return cpu.run()
 def test_loop_and_arithmetic(self):
  # 覆盖 while、局部变量和有符号算术的基本控制流。
  result=self.run_source('int16_t fpga_main(){ int16_t x=0; int16_t i=4; while(i>=0){ x=x+i; i=i-1; } return x; }')
  self.assertEqual(result.acc,10);self.assertIsNone(result.fault)
 def test_sign_safe_compare(self):
  # 最小负数不能简单取负，因此比较生成路径需要特别覆盖。
  result=self.run_source('int16_t fpga_main(){ int16_t a=-32768; int16_t b=1; if(a<b) return 9; else return 2; }')
  self.assertEqual(result.acc,9)
 def test_unsigned_compare_uses_high_bit_partition(self):
  # 无符号高位为 1 的数应大于小正数。
  result=self.run_source('int16_t fpga_main(){ uint16_t a=0xFFFF; uint16_t b=1; if(a>b) return 8; return 0; }')
  self.assertEqual(result.acc,8)
 def test_advanced_wide_address(self):
  # 高级配置应能执行 16 位数据地址的两字指令。
  image=assemble_text('.entry s\ns: LDI 0x1234\nSTORE16 x\nLOAD16 x\nHALT\nx: .word 0\n','advanced')
  cpu=ReferenceCpu('advanced');cpu.load_words(image.words,image.entry_word);self.assertEqual(cpu.run().acc,0x1234)
 def test_boolean_normalization(self):
  # C/C++ 语义中非零赋给 bool 后必须规范为 1。
  self.assertEqual(self.run_source('bool fpga_main(){ bool x=2; return x; }').acc,1)
 def test_short_circuit_skips_multiplier_side_effect(self):
  # || 右侧不可执行，以防它改变乘法结果寄存器 MR。
  result=self.run_source('bool fpga_main(){ return 1 || (32767 * 32767); }')
  self.assertEqual(result.acc,1)
  self.assertEqual(result.mr,0)
 def test_lexical_scope(self):
  # 同名内层变量遮蔽外层变量，离开作用域后也不能再引用。
  self.assertEqual(self.run_source('int16_t fpga_main(){ int16_t x=8; { int16_t x=3; } return x; }').acc,8)
  with self.assertRaises(CompileError):
   compile_cpp('int16_t fpga_main(){ { int16_t x=3; } return x; }')

if __name__=="__main__": unittest.main()
