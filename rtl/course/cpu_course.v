`timescale 1ns / 1ps
`default_nettype none

// Strict course-profile CPU.
//
// This is the small, directly explainable implementation used for the course
// experiment.  It has 16-bit data words, an 8-bit program/data address space
// and one accumulator.  The control unit is genuinely microprogrammed: CAR
// selects a control-store row, the row emits one datapath operation, then its
// next-address rule selects the next row.
//
// Instruction and data RAM are supplied by the board wrapper as independent,
// synchronous read ports.  A read response is therefore consumed in a later
// microcycle.  No part of this CPU assumes a combinational RAM read.
module cpu_course (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire        stop,
    input  wire [15:0] entry,
    input  wire [15:0] limit,
    output reg         running,
    output reg         done,
    output reg         fault,
    output wire [15:0] acc,
    output wire [15:0] mr,
    output wire [15:0] pc,
    output reg  [31:0] cycles,
    output reg  [31:0] retired,
    output wire [15:0] ia,
    output wire [15:0] da,
    output wire        dw,
    output wire [15:0] wd,
    input  wire [15:0] iq,
    input  wire        step_enable,
    output wire [63:0] debug_front,
    output wire [15:0] debug_br,
    input  wire [15:0] dq
);
    // Architectural and datapath registers.  ACC, MR and PC are exported as
    // processor state.  MAR, MBR, IR and BR are internal registers which make
    // the fetch/read/execute sequence visible in simulation and on the ILA.
    reg [15:0] acc_r;  // 累加器、乘积低半字
    reg [15:0] mr_r;  // 乘积高半字
    reg [15:0] br_r;  // 数据口读回的操作数
    reg [15:0] mbr_r;  // 主存返回的指令字
    reg [7:0]  pc_r;  // 课程核的八位程序字地址
    reg [7:0]  mar_r;  // 当前主存字地址
    reg [7:0]  ir_r;  // 已取指令的操作码
    reg        start_q;  // 上拍启动电平，用于检测上升沿
    // Explicit sign extension keeps the product width independent of
    // expression-sizing rules in different Verilog simulators/synthesizers.
    wire signed [31:0] mpy_lhs = { {16{acc_r[15]}}, acc_r };
    wire signed [31:0] mpy_rhs = { {16{br_r[15]}}, br_r };
    wire signed [31:0] mpy_product = mpy_lhs * mpy_rhs;

    // CAR and a compact control-store word.  The microcode is deliberately
    // separated from the datapath executor: opcode decode chooses an entry,
    // while every instruction action is issued by a control-store uop.
    // `uop` controls data movement or ALU work.  `next_kind` and `next_target`
    // control only CAR, like a small next-address generator.
    reg [4:0] car;  // 当前微地址
    reg [5:0] uop;  // 控制存储器输出的微操作
    reg [1:0] next_kind;  // 下一微地址选择方式
    reg [4:0] next_target;  // 控制字指定的跳转微地址

    // Kinds of control-store transition.
    localparam [1:0] NK_SEQ       = 2'd0;
    localparam [1:0] NK_JUMP      = 2'd1;
    localparam [1:0] NK_DECODE    = 2'd2;
    localparam [1:0] NK_AFTER_RD  = 2'd3;

    // Micro-operations.  Each named value corresponds to the data-path action
    // described in rtl/course/README.md's full CAR table.
    localparam [5:0] U_FETCH_ADDR = 6'd0;
    localparam [5:0] U_FETCH_MBR  = 6'd1;
    localparam [5:0] U_DECODE     = 6'd2;
    localparam [5:0] U_DATA_REQ   = 6'd3;
    localparam [5:0] U_BR_FROM_DQ = 6'd4;
    localparam [5:0] U_LOAD       = 6'd5;
    localparam [5:0] U_ADD        = 6'd6;
    localparam [5:0] U_SUB        = 6'd7;
    localparam [5:0] U_MPY        = 6'd8;
    localparam [5:0] U_AND        = 6'd9;
    localparam [5:0] U_OR         = 6'd10;
    localparam [5:0] U_NOT        = 6'd11;
    localparam [5:0] U_SHIFTR     = 6'd12;
    localparam [5:0] U_SHIFTL     = 6'd13;
    localparam [5:0] U_STORE      = 6'd14;
    localparam [5:0] U_JMPGEZ     = 6'd15;
    localparam [5:0] U_JMP        = 6'd16;
    localparam [5:0] U_HALT       = 6'd17;
    localparam [5:0] U_FAULT      = 6'd18;

    // Micro-addresses.  Address 3 is intentionally unused.  Unused values
    // decode to U_FAULT through the control-store default case.
    localparam [4:0] C_FETCH      = 5'd0;
    localparam [4:0] C_FETCH_MBR  = 5'd1;
    localparam [4:0] C_DECODE     = 5'd2;
    localparam [4:0] C_DATA_REQ   = 5'd4;
    localparam [4:0] C_BR_FROM_DQ = 5'd5;
    localparam [4:0] C_LOAD       = 5'd6;
    localparam [4:0] C_ADD        = 5'd7;
    localparam [4:0] C_SUB        = 5'd8;
    localparam [4:0] C_MPY        = 5'd9;
    localparam [4:0] C_AND        = 5'd10;
    localparam [4:0] C_OR         = 5'd11;
    localparam [4:0] C_NOT        = 5'd12;
    localparam [4:0] C_SHIFTR     = 5'd13;
    localparam [4:0] C_SHIFTL     = 5'd14;
    localparam [4:0] C_STORE      = 5'd15;
    localparam [4:0] C_JMPGEZ     = 5'd16;
    localparam [4:0] C_JMP        = 5'd17;
    localparam [4:0] C_HALT       = 5'd18;
    localparam [4:0] C_FAULT      = 5'd19;

    // Sequential and fixed-jump rows share this simple next-address path.
    // Decode and after-read rows select their target in the clocked executor.
    wire [4:0] fixed_next = (next_kind == NK_SEQ)  ? (car + 5'd1) :
                            (next_kind == NK_JUMP) ? next_target : C_FAULT;

    // The control store.  C_DATA_REQ is a required timing microcycle for the
    // synchronous data RAM; C_BR_FROM_DQ samples its registered response.
    // The default makes an unlisted CAR value fault deterministically instead
    // of accidentally executing a neighbouring microprogram sequence.
    always @* begin  // 按CAR组合读取控制表
        uop         = U_FAULT;
        next_kind   = NK_JUMP;
        next_target = C_FAULT;
        case (car)
            C_FETCH: begin
                uop = U_FETCH_ADDR; next_kind = NK_SEQ;
            end
            C_FETCH_MBR: begin
                uop = U_FETCH_MBR; next_kind = NK_SEQ;
            end
            C_DECODE: begin
                uop = U_DECODE; next_kind = NK_DECODE;
            end
            C_DATA_REQ: begin
                uop = U_DATA_REQ; next_kind = NK_SEQ;
            end
            C_BR_FROM_DQ: begin
                uop = U_BR_FROM_DQ; next_kind = NK_AFTER_RD;
            end
            C_LOAD: begin
                uop = U_LOAD; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_ADD: begin
                uop = U_ADD; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_SUB: begin
                uop = U_SUB; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_MPY: begin
                uop = U_MPY; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_AND: begin
                uop = U_AND; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_OR: begin
                uop = U_OR; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_NOT: begin
                uop = U_NOT; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_SHIFTR: begin
                uop = U_SHIFTR; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_SHIFTL: begin
                uop = U_SHIFTL; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_STORE: begin
                uop = U_STORE; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_JMPGEZ: begin
                uop = U_JMPGEZ; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_JMP: begin
                uop = U_JMP; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_HALT: begin
                uop = U_HALT; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            C_FAULT: begin
                uop = U_FAULT; next_kind = NK_JUMP; next_target = C_FETCH;
            end
            default: begin end
        endcase
    end

    // First-level dispatch after IR has received the instruction opcode.
    function [4:0] decode_entry;
        input [7:0] opcode;
        begin
            case (opcode)
                8'h01: decode_entry = C_STORE;
                8'h02, 8'h03, 8'h04, 8'h08,
                8'h0a, 8'h0b, 8'h0c: decode_entry = C_DATA_REQ;
                8'h05: decode_entry = C_JMPGEZ;
                8'h06: decode_entry = C_JMP;
                8'h07: decode_entry = C_HALT;
                8'h0d: decode_entry = C_SHIFTR;
                8'h0e: decode_entry = C_SHIFTL;
                default: decode_entry = C_FAULT;
            endcase
        end
    endfunction

    // Second-level dispatch after BR has received a memory operand.  Keeping
    // this separate lets LOAD, ADD, MPY and logical operations share the same
    // synchronous memory-read prefix at CAR 04 and 05.
    function [4:0] after_read_entry;
        input [7:0] opcode;
        begin
            case (opcode)
                8'h02: after_read_entry = C_LOAD;
                8'h03: after_read_entry = C_ADD;
                8'h04: after_read_entry = C_SUB;
                8'h08: after_read_entry = C_MPY;
                8'h0a: after_read_entry = C_AND;
                8'h0b: after_read_entry = C_OR;
                8'h0c: after_read_entry = C_NOT;
                default: after_read_entry = C_FAULT;
            endcase
        end
    endfunction

    // At C_FETCH the instruction address selects PC directly, so a registered
    // synchronous RAM returns iq in time for C_FETCH_MBR.  All other cycles
    // expose MAR, which is also the course data address register.
    // Instruction address uses PC only in the fetch-address microcycle.  The
    // remaining cycles expose MAR, which lets the same external dual-port RAM
    // service instruction fetch and data access with separate read ports.
    assign ia = {8'h00, (car == C_FETCH ? pc_r : mar_r)};  // A口取指，首拍选PC，其余选MAR
    assign da = {8'h00, mar_r};  // B口数据地址取自MAR
    assign dw = step_enable && running && (car == C_STORE);  // 运行中仅STORE微步骤允许写入
    assign wd = acc_r;  // B口写入ACC
    // 保留原有快照长度，课程核尾部字用于 BR。
    assign debug_front = {3'b0, next_kind, next_target, uop, mbr_r, 8'b0, mar_r, ir_r, 3'b0, car};
    assign debug_br = br_r;
    assign acc = acc_r;
    assign mr = mr_r;
    assign pc = {8'h00, pc_r};

    // One microcycle is executed per rising edge while `running` is true.
    // The case statement below is the data-path half of the microprogram.
    always @(posedge clk) begin  // 时钟沿执行微操作并推进CAR
        if (rst) begin
            running <= 1'b0;
            done    <= 1'b0;
            fault   <= 1'b0;
            acc_r   <= 16'h0000;
            mr_r    <= 16'h0000;
            br_r    <= 16'h0000;
            mbr_r   <= 16'h0000;
            pc_r    <= 8'h00;
            mar_r   <= 8'h00;
            ir_r    <= 8'h00;
            car     <= C_FETCH;
            cycles  <= 32'd0;
            retired <= 32'd0;
            start_q <= 1'b0;
        end else begin
            start_q <= start;
            // A rising START creates a clean architectural run.  The course
            // profile cannot start above FFH and accepts limit=0 as full RAM.
            if (!running && start && !start_q) begin
                running <= 1'b0;
                done    <= 1'b0;
                fault   <= 1'b0;
                acc_r   <= 16'h0000;
                mr_r    <= 16'h0000;
                br_r    <= 16'h0000;
                mbr_r   <= 16'h0000;
                mar_r   <= 8'h00;
                ir_r    <= 8'h00;
                car     <= C_FETCH;
                cycles  <= 32'd0;
                retired <= 32'd0;
                if ((entry[15:8] != 8'h00) ||
                    ((limit != 16'h0000) && (limit > 16'd256)) ||
                    ((limit != 16'h0000) && (entry >= limit))) begin
                    pc_r  <= 8'h00;
                    fault <= 1'b1;
                end else begin
                    pc_r    <= entry[7:0];
                    running <= 1'b1;
                end
            end else if (running && step_enable) begin
                cycles <= cycles + 32'd1;
                case (uop)
                    // Fetch path.  The RAM sees PC at 00, returns the word at
                    // 01, and the decoder splits it into opcode and operand at
                    // 02.  PC increments before the instruction executes.
                    U_FETCH_ADDR: begin
                        mar_r <= pc_r;
                        if ((limit != 16'h0000) && ({8'h00, pc_r} >= limit)) begin
                            running <= 1'b0;
                            fault   <= 1'b1;
                            car     <= C_FAULT;
                        end else begin
                            car <= fixed_next;
                        end
                    end
                    U_FETCH_MBR: begin
                        mbr_r <= iq;
                        car   <= fixed_next;
                    end
                    U_DECODE: begin
                        ir_r  <= mbr_r[15:8];
                        mar_r <= mbr_r[7:0];
                        pc_r  <= pc_r + 8'd1;
                        car   <= decode_entry(mbr_r[15:8]);
                    end
                    // Timing-only state for registered data RAM.  MAR was
                    // loaded at decode and remains stable for the read.
                    U_DATA_REQ: car <= fixed_next;
                    U_BR_FROM_DQ: begin
                        br_r <= dq;
                        car  <= after_read_entry(ir_r);
                    end
                    // Every completed instruction increments `retired`.  The
                    // repeated stop check gives the external STOP request an
                    // architectural boundary between completed instructions.
                    U_LOAD: begin
                        acc_r   <= br_r;
                        retired <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_ADD: begin
                        acc_r   <= acc_r + br_r;
                        retired <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_SUB: begin
                        acc_r   <= acc_r - br_r;
                        retired <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_MPY: begin
                        {mr_r, acc_r} <= mpy_product;
                        retired       <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_AND: begin
                        acc_r   <= acc_r & br_r;
                        retired <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_OR: begin
                        acc_r   <= acc_r | br_r;
                        retired <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_NOT: begin
                        acc_r   <= ~br_r;
                        retired <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_SHIFTR: begin
                        if (mar_r != 8'h00) begin
                            running <= 1'b0; fault <= 1'b1; car <= C_FAULT;
                        end else begin
                            acc_r   <= {1'b0, acc_r[15:1]};
                            retired <= retired + 32'd1;
                            if (stop) begin running <= 1'b0; done <= 1'b1; end
                            car <= fixed_next;
                        end
                    end
                    U_SHIFTL: begin
                        if (mar_r != 8'h00) begin
                            running <= 1'b0; fault <= 1'b1; car <= C_FAULT;
                        end else begin
                            acc_r   <= {acc_r[14:0], 1'b0};
                            retired <= retired + 32'd1;
                            if (stop) begin running <= 1'b0; done <= 1'b1; end
                            car <= fixed_next;
                        end
                    end
                    U_STORE: begin
                        retired <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_JMPGEZ: begin
                        if (!acc_r[15]) pc_r <= mar_r;
                        retired <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_JMP: begin
                        pc_r     <= mar_r;
                        retired  <= retired + 32'd1;
                        if (stop) begin running <= 1'b0; done <= 1'b1; end
                        car <= fixed_next;
                    end
                    U_HALT: begin
                        if (mar_r != 8'h00) begin
                            running <= 1'b0; fault <= 1'b1; car <= C_FAULT;
                        end else begin
                            running <= 1'b0; done <= 1'b1;
                            retired <= retired + 32'd1;
                            car <= fixed_next;
                        end
                    end
                    default: begin
                        running <= 1'b0;
                        fault   <= 1'b1;
                        car     <= C_FAULT;
                    end
                endcase
            end
        end
    end
endmodule

`default_nettype wire
