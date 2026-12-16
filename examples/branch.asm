; 高级版条件分支示例。最终 ACC 为 1，因为 12 - 7 >= 0。
.entry start
start:
  LDI 12
  SUB16 threshold
  JMPGEZ16 at_least
  LDI 0
  HALT
at_least:
  LDI 1
  HALT
; 常量位于同一主存镜像，LDI 之后由 SUB16 经 RAM 读取。
threshold: .word 7
