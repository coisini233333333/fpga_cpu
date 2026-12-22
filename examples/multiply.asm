; 课程核有符号乘法，ACC=001EH，MR=0000H。
.entry start
start:
  LOAD a
  MPY b
  HALT
a: .word 6
b: .word 5
