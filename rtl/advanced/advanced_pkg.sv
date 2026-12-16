`timescale 1ns/1ps
// 执行类型由控制存储器、调度器和运算单元共用，避免三份编码表不同步。C:\Users\Flechazo233\Desktop\大三上\fpga_cpu
package advanced_pkg;
    localparam [4:0]
        K_NOP   = 5'd0, K_STORE = 5'd1, K_LOAD  = 5'd2,
        K_ADD   = 5'd3, K_SUB   = 5'd4, K_BRGE  = 5'd5,
        K_JMP   = 5'd6, K_HALT  = 5'd7, K_MPY   = 5'd8,
        K_AND   = 5'd9, K_OR    = 5'd10, K_NOT  = 5'd11,
        K_SHR   = 5'd12, K_SHL  = 5'd13, K_LDI  = 5'd14,
        K_LDIND = 5'd15, K_STIND= 5'd16, K_STMR = 5'd17;

    localparam [2:0] U_WAIT=0, U_MBR=1, U_DECODE=2, U_EXT=3, U_LATCH=4, U_ALLOC=5;
endpackage
