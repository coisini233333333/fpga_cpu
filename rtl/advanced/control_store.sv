`timescale 1ns/1ps

// Control memory for the advanced core.
//
// CAR is the only CM address.  The opcode dispatcher below computes a *micro
// entry address*, then this ROM returns the row at that address.  CBR holds
// the returned row until the allocation microoperation consumes it.
module cpu_advanced_control_store (
    input  logic [4:0] car,
    output logic [2:0] u_step,
    output logic [4:0] u_next,
    output logic [4:0] u_kind,
    output logic       u_mem_need,
    output logic       u_write_acc,
    output logic       u_write_mr,
    output logic [1:0] u_src_sel,       // 0 none, 1 ACC version, 2 MR version
    output logic       u_front_block,
    output logic       u_front_stop,
    output logic       u_fault
);
    import advanced_pkg::*;
    always_comb begin
        // 执行行的默认后继为 01，分派行的动态目标由微定序器选择。
        u_step = U_LATCH;
        u_next = 5'h01;
        u_kind = 5'd0;
        u_mem_need = 1'b0;
        u_write_acc = 1'b0;
        u_write_mr = 1'b0;
        u_src_sel = 2'd0;
        u_front_block = 1'b0;
        u_front_stop = 1'b0;
        u_fault = 1'b0;
        case (car)
            5'h00: begin u_step=U_WAIT;   u_next=5'h02; end // MAR 已稳定，等待同步读
            5'h02: begin u_step=U_MBR;    u_next=5'h16; end // MBR ← 主存
            5'h16: begin u_step=U_DECODE; u_next=5'h03; end // IR ← opcode，按长度分派
            5'h03: begin u_step=U_WAIT;   u_next=5'h04; end // 第二个字
            5'h04: begin u_step=U_EXT;    u_next=5'h1f; end // 以 IR 决定执行入口
            5'h01: begin u_step=U_ALLOC;  u_next=5'h00; end // 等待 ROB 接收
            5'h05: begin u_kind=K_STORE;  u_src_sel=1; end
            5'h06: begin u_kind=K_LOAD;  u_mem_need=1; u_write_acc=1; end
            5'h07: begin u_kind=K_ADD;  u_mem_need=1; u_write_acc=1; u_src_sel=1; end
            5'h08: begin u_kind=K_SUB;  u_mem_need=1; u_write_acc=1; u_src_sel=1; end
            5'h09: begin u_kind=K_BRGE;  u_src_sel=1; u_front_block=1; end
            5'h0a: begin u_kind=K_JMP;  u_front_block=1; end
            5'h0b: begin u_kind=K_HALT;  u_front_stop=1; end
            5'h0c: begin u_kind=K_MPY;  u_mem_need=1; u_write_acc=1; u_write_mr=1; u_src_sel=1; end
            5'h0d: begin u_kind=K_AND;  u_mem_need=1; u_write_acc=1; u_src_sel=1; end
            5'h0e: begin u_kind=K_OR; u_mem_need=1; u_write_acc=1; u_src_sel=1; end
            5'h0f: begin u_kind=K_NOT; u_mem_need=1; u_write_acc=1; end
            5'h10: begin u_kind=K_SHR; u_write_acc=1; u_src_sel=1; end
            5'h11: begin u_kind=K_SHL; u_write_acc=1; u_src_sel=1; end
            5'h12: begin u_kind=K_LDI; u_write_acc=1; end
            5'h13: begin u_kind=K_LDIND; u_mem_need=1; u_write_acc=1; end
            5'h14: begin u_kind=K_STIND; u_mem_need=1; u_src_sel=1; end
            5'h15: begin u_kind=K_STMR; u_src_sel=2; end
            5'h1f: u_fault=1'b1;
            default: u_fault=1'b1;
        endcase
    end
endmodule

// This is a next-address decoder, not the control memory.  It maps the
// instruction opcode to the CM entry that CAR will read on its next cycle.
module cpu_advanced_micro_dispatch(
    input logic [7:0] opcode, output logic [4:0] entry, output logic is_extended
);
    always_comb begin
        is_extended = 1'b0;
        case (opcode)
            8'h01,8'h81: entry=5'h05; 8'h02,8'h82: entry=5'h06;
            8'h03,8'h83: entry=5'h07; 8'h04,8'h84: entry=5'h08;
            8'h05,8'h85: entry=5'h09; 8'h06,8'h86: entry=5'h0a;
            8'h07: entry=5'h0b; 8'h08,8'h88: entry=5'h0c;
            8'h0a,8'h8a: entry=5'h0d; 8'h0b,8'h8b: entry=5'h0e;
            8'h0c,8'h8c: entry=5'h0f; 8'h0d: entry=5'h10;
            8'h0e: entry=5'h11; 8'h90: entry=5'h12; 8'h91: entry=5'h13;
            8'h92: entry=5'h14; 8'h93: entry=5'h15; default: entry=5'h1f;
        endcase
        case (opcode)
            8'h81,8'h82,8'h83,8'h84,8'h85,8'h86,8'h88,8'h8a,8'h8b,
            8'h8c,8'h90,8'h91,8'h92,8'h93: is_extended=1'b1;
            default: ;
        endcase
    end
endmodule
