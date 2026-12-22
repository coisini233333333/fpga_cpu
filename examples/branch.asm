; 课程核条件跳转，12 - 7 非负，ACC=0001H。
.entry start
start:
  LOAD value
  SUB threshold
  JMPGEZ at_least
  LOAD zero
  HALT
at_least:
  LOAD one
  HALT
value: .word 12
threshold: .word 7
zero: .word 0
one: .word 1
