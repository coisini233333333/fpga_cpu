; 讲义第 8 页。保持 00..0B 的原始机器字，结果保存在 A4。
; 最后一次 SUB 得到 -1，JMPGEZ 不跳转，所以停机时 ACC = FFFF。
.entry start
start: LOAD zero
       STORE sum
       LOAD hundred
       STORE temp
loop:  LOAD sum
       ADD temp
       STORE sum
       LOAD temp
       SUB one
       STORE temp
       JMPGEZ loop
       HALT

.org 0xA0
zero:    .word 0
one:     .word 1
hundred: .word 100
temp:    .word 0
sum:     .word 0
