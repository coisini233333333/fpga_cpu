; 高级版乘法示例。6 * 5 的低 16 位进入 ACC，最终为 30。
.entry start
start:
  LOAD16 a
  MPY16 b
  HALT
; 主存操作数。MPY16 同时更新 ACC 和 MR。
a: .word 6
b: .word 5
