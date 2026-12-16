`timescale 1ns/1ps
// 微定序器只持有一条待分配指令。blocked 时分支还没有提交，
// ready=0 时后端尚未接收 CBR，二者都不能重复递增 PC。
module cpu_advanced_frontend (
    input logic clk, rst, launch, running, cancel, blocked, ready, redirect,
    input logic [15:0] entry, target, limit, iq,
    output logic [15:0] mar, arg, next_pc,
    output logic [4:0] car,
    output logic fetch_pending, decode_pending,
    output logic cbr_valid, cbr_fault, cbr_mem_need, cbr_write_acc, cbr_write_mr,
    output logic cbr_front_block, cbr_front_stop,
    output logic [1:0] cbr_src_sel,
    output logic [4:0] cbr_kind,
    output wire accept, invalid
);
    import advanced_pkg::*;
    logic [15:0] mbr;
    logic [7:0] ir;
    logic [4:0] micro_entry;
    logic wide;
    logic [4:0] cm_next;
    logic [2:0] cm_step;
    logic [4:0] cm_kind;
    logic [1:0] cm_src_sel;
    logic cm_mem_need, cm_write_acc, cm_write_mr, cm_front_block, cm_front_stop, cm_fault;
    // 首字译码用 MBR，扩展字到达时必须使用先前保存在 IR 的操作码。
    cpu_advanced_micro_dispatch micro_dispatch (
        .opcode(cm_step == U_EXT ? ir : mbr[15:8]), .entry(micro_entry), .is_extended(wide)
    );
    cpu_advanced_control_store control_store (
        .car(car), .u_step(cm_step), .u_next(cm_next), .u_kind(cm_kind),
        .u_src_sel(cm_src_sel), .u_mem_need(cm_mem_need), .u_write_acc(cm_write_acc),
        .u_write_mr(cm_write_mr), .u_front_block(cm_front_block),
        .u_front_stop(cm_front_stop), .u_fault(cm_fault)
    );

    wire enabled = running && !cancel && !blocked;
    wire consume = enabled && cm_step == U_ALLOC && cbr_valid && ready;
    assign accept = consume && !cbr_fault;
    assign invalid = consume && cbr_fault;
    wire outside_ram = mar > 16'hffef || (limit != 0 && mar >= limit);
    wire bad_extension = mbr[7:0] != 0 || mar >= 16'hffef ||
                         (limit != 0 && mar + 16'd1 >= limit);
    wire bad_reserved = (mbr[15:8] == 8'h07 || mbr[15:8] == 8'h0d ||
                         mbr[15:8] == 8'h0e) && mbr[7:0] != 0;

    always_ff @(posedge clk) begin
        if (rst || launch || cancel || redirect) begin
            car <= 0;
            mar <= rst ? 16'd0 : (launch ? entry : target);
            fetch_pending <= !rst && !cancel && (launch || redirect);
            decode_pending <= 0;
            mbr <= 0;
            ir <= 0;
            arg <= 0;
            next_pc <= 0;
            cbr_valid <= 0;
            cbr_fault <= 0;
            cbr_kind <= K_NOP;
            cbr_src_sel <= 0;
            cbr_mem_need <= 0;
            cbr_write_acc <= 0;
            cbr_write_mr <= 0;
            cbr_front_block <= 0;
            cbr_front_stop <= 0;
        end else if (enabled) begin
            // CM 的公共行产生传送使能与固定后继。分派行按指令选择后继。
            case (cm_step)
                U_WAIT: car <= cm_next;
                U_MBR: begin
                    mbr <= iq;
                    car <= cm_next;
                end
                U_DECODE: begin
                    ir <= mbr[15:8];
                    arg <= {8'd0,mbr[7:0]};
                    next_pc <= mar + 16'd1;
                    if (outside_ram || bad_reserved || (wide && bad_extension)) begin
                        car <= 5'h1f;
                        fetch_pending <= 0;
                        decode_pending <= 1;
                    end else if (wide) begin
                        mar <= mar + 16'd1;
                        car <= cm_next;
                    end else begin
                        car <= micro_entry;
                        fetch_pending <= 0;
                        decode_pending <= 1;
                    end
                end
                U_EXT: begin
                    arg <= iq;
                    next_pc <= mar + 16'd1;
                    car <= micro_entry;
                    fetch_pending <= 0;
                    decode_pending <= 1;
                end
                U_LATCH: begin
                    // CM 到 CBR。如此后 ROB 已满，整组控制字段保持至成功交接。
                    cbr_valid <= 1;
                    cbr_fault <= cm_fault;
                    cbr_kind <= cm_kind;
                    cbr_src_sel <= cm_src_sel;
                    cbr_mem_need <= cm_mem_need;
                    cbr_write_acc <= cm_write_acc;
                    cbr_write_mr <= cm_write_mr;
                    cbr_front_block <= cm_front_block;
                    cbr_front_stop <= cm_front_stop;
                    car <= cm_next;
                end
                U_ALLOC: if (consume) begin
                    cbr_valid <= 0;
                    decode_pending <= 0;
                    car <= cm_next;
                    if (!cbr_front_block && !cbr_front_stop && !cbr_fault) begin
                        mar <= next_pc;
                        fetch_pending <= 1;
                    end
                end
                default: car <= 5'h1f;
            endcase
        end
    end
endmodule
