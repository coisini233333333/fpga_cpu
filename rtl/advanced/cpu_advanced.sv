`timescale 1ns/1ps
// Advanced teaching CPU.
//
// The core implements a 16-bit accumulator ISA.  Instruction memory and data
// memory are two logical ports supplied by the SoC wrapper.  In the FPGA top
// level they map to ports of the same dual-port block RAM.
//
// Front end.  Fetch, decode, register-renaming and ROB allocation accept
// instructions in program order. See micro_frontend.sv for the CAR sequencing.
//
// Back end.  An eight-entry reorder buffer keeps an instruction's operands,
// result and completion state together.  Its ready-entry scan can issue a
// younger ready operation ahead of an older stalled operation.  Results are
// written into ROB entries.  The architectural ACC, MR and PC change only as
// the ROB head retires, so external state remains program ordered.
//
// Memory rule.  One data transaction may be outstanding.  Loads are selected
// from oldest to youngest until an unfinished store is encountered.  A store
// writes RAM only after it reaches the ROB head.  This preserves memory order
// without requiring a store buffer or cache-coherence machinery.
module cpu_advanced (
    input  logic        clk,
    input  logic        rst,
    input  logic        start,
    input  logic        stop,
    input  logic [15:0] entry,
    input  logic [15:0] limit,
    output logic        running,
    output logic        done,
    output logic        fault,
    output logic [15:0] acc,
    output logic [15:0] mr,
    output logic [15:0] pc,
    output logic [31:0] cycles,
    output logic [31:0] retired,
    output logic [15:0] ia,
    output logic [15:0] da,
    output logic        dw,
    output logic [15:0] wd,
    input  logic [15:0] iq,
    input  logic [15:0] dq
);
    // ROB slot count and derived index width.  Tags add a generation bit to
    // this index, so a recycled slot cannot satisfy an old dependency.
    localparam integer DEPTH = 8;
    localparam integer IDXW  = 3;
    // FFF0..FFFF are kept outside normal program addressing by the SoC image
    // contract.  They remain available for future memory-mapped extensions.
    localparam [15:0] RAM_LAST = 16'hffef;
    // Deterministic model of the multi-cycle signed multiplier latency.
    localparam integer MUL_DELAY = 12;

    import advanced_pkg::*;

    // Reorder-buffer storage.  Every field uses the same slot index.  This is
    // intentionally explicit rather than a SystemVerilog struct to keep the
    // design easy to inspect in Vivado's RTL and ILA views.
    logic [4:0] rob_kind       [0:DEPTH-1]; // execution class K_*
    logic       rob_valid      [0:DEPTH-1];
    logic       rob_gen        [0:DEPTH-1]; // toggles each time a slot is allocated
    logic       rob_complete   [0:DEPTH-1];
    (* mark_debug = "true" *) logic rob_exec_started [0:DEPTH-1];
    logic       rob_mem_need   [0:DEPTH-1];
    logic       rob_mem_done   [0:DEPTH-1];
    logic       rob_mem_issued [0:DEPTH-1];
    // Indirect instructions use phase 0 to fetch an effective address and
    // phase 1 to fetch the final operand or issue the final store.
    logic       rob_mem_phase  [0:DEPTH-1];
    logic [15:0] rob_addr      [0:DEPTH-1];
    logic [15:0] rob_mem_val   [0:DEPTH-1];
    logic [15:0] rob_result_acc[0:DEPTH-1];
    logic [15:0] rob_result_mr [0:DEPTH-1];
    logic       rob_writes_acc [0:DEPTH-1];
    logic       rob_writes_mr  [0:DEPTH-1];
    logic       rob_src_wait   [0:DEPTH-1];
    logic [3:0] rob_src_tag    [0:DEPTH-1]; // {generation,index}
    logic       rob_src_is_mr  [0:DEPTH-1];
    logic [15:0] rob_src_val   [0:DEPTH-1];
    logic       rob_branch_taken [0:DEPTH-1];
    logic [15:0] rob_next_pc   [0:DEPTH-1];

    // head retires in order, tail allocates in order, issue_rr avoids always
    // favouring slot zero when several independent operations are ready.
    logic [IDXW-1:0] rob_head, rob_tail, issue_rr;
    logic [IDXW:0]   rob_count;
    // Tiny rename map.  A valid tag means the architectural ACC or MR value
    // will be produced by that ROB entry.  Consumers record the old map before
    // their own destination updates it, which removes WAW and WAR hazards.
    logic            rat_acc_valid, rat_mr_valid;
    logic [3:0]      rat_acc_tag, rat_mr_tag;

    logic front_block, front_stop;
    (* mark_debug="true" *) wire fetch_pending, decode_pending;
    (* mark_debug="true" *) wire [4:0] car, cbr_kind;
    (* mark_debug="true" *) wire cbr_valid;
    wire cbr_mem_need, cbr_write_acc, cbr_write_mr, cbr_front_block, cbr_front_stop, cbr_fault;
    wire [1:0] cbr_src_sel;
    wire [15:0] decode_arg, decode_next_pc;
    wire accept, invalid;
    // 禁止同拍分配与提交，以免两次修改 ROB 计数或丢失刚提交的源。
    wire ready = rob_count < DEPTH && !(rob_count != 0 && rob_complete[rob_head]);
    wire redirect = running && rob_count != 0 && rob_valid[rob_head] &&
                    rob_complete[rob_head] && (rob_kind[rob_head]==K_BRGE || rob_kind[rob_head]==K_JMP);
    wire [15:0] target = rob_branch_taken[rob_head] ? rob_addr[rob_head] : rob_next_pc[rob_head];
    cpu_advanced_frontend frontend(
        .clk(clk), .rst(rst), .launch(start && !running), .running(running),
        .cancel(running && (stop || front_stop)), .blocked(front_block), .ready(ready),
        .redirect(redirect), .target(target), .entry(entry), .limit(limit), .iq(iq), .mar(ia),
        .arg(decode_arg), .next_pc(decode_next_pc), .car(car),
        .fetch_pending(fetch_pending), .decode_pending(decode_pending),
        .cbr_valid(cbr_valid), .cbr_fault(cbr_fault), .cbr_kind(cbr_kind),
        .cbr_mem_need(cbr_mem_need), .cbr_write_acc(cbr_write_acc), .cbr_write_mr(cbr_write_mr),
        .cbr_src_sel(cbr_src_sel), .cbr_front_block(cbr_front_block), .cbr_front_stop(cbr_front_stop),
        .accept(accept), .invalid(invalid)
    );

    // Single outstanding external data-RAM transaction.  `mem_idx` identifies
    // the ROB owner so the returned dq value cannot be attributed to another
    // instruction.
    logic        mem_busy, mem_is_store;
    logic [1:0]  mem_wait;
    logic [IDXW-1:0] mem_idx;
    logic [15:0] mem_addr;
    (* mark_debug="true" *) logic mul_busy;
    logic [3:0]  mul_count;
    logic [IDXW-1:0] mul_idx;
    logic signed [31:0] mul_product;
    // Temporary loop and selection variables used inside the clocked process.
    // They synthesize as control logic, not state registers.
    integer i, j;
    integer sel;
    integer scan_idx;
    integer dep_idx;
    integer blocked;
    logic [3:0] alloc_tag;

    // 只有一个就绪槽位获得执行端口。等乘法器时允许独立 ALU 操作先行。
    wire [7:0] eligible;
    wire [2:0] grant;
    wire issue;
    wire [15:0] alu_result;
    wire signed [31:0] product;
    for (genvar g=0; g<DEPTH; g=g+1) begin : ready_mask
        assign eligible[g] = rob_valid[g] && !rob_complete[g] && !rob_exec_started[g] &&
            !rob_src_wait[g] && (!rob_mem_need[g] || rob_mem_done[g]) &&
            rob_kind[g]!=K_STORE && rob_kind[g]!=K_STMR && rob_kind[g]!=K_STIND &&
            !(rob_kind[g]==K_MPY && mul_busy);
    end
    cpu_advanced_issue scheduler(.ready(eligible), .first(issue_rr), .valid(issue), .slot(grant));
    cpu_advanced_alu alu(.kind(rob_kind[grant]), .src(rob_src_val[grant]),
        .br(rob_mem_val[grant]), .imm(rob_addr[grant]), .result(alu_result), .product(product));

    assign da = mem_addr;
    // A write occupies one complete clock interval after its head-only launch.
    assign dw = mem_busy && mem_is_store;
    assign wd = rob_src_val[mem_idx];

    always_ff @(posedge clk) begin
        if (rst) begin
            // Reset removes all speculative state.  RAM is owned by the SoC
            // loader and is intentionally not cleared by a processor reset.
            running <= 1'b0;
            done <= 1'b0;
            fault <= 1'b0;
            acc <= 16'd0;
            mr <= 16'd0;
            pc <= 16'd0;
            cycles <= 32'd0;
            retired <= 32'd0;
            rob_head <= '0;
            rob_tail <= '0;
            rob_count <= '0;
            issue_rr <= '0;
            rat_acc_valid <= 1'b0;
            rat_mr_valid <= 1'b0;
            rat_acc_tag <= '0;
            rat_mr_tag <= '0;
            front_block <= 1'b0;
            front_stop <= 1'b0;
            mem_busy <= 1'b0;
            mem_is_store <= 1'b0;
            mem_wait <= '0;
            mem_idx <= '0;
            mem_addr <= '0;
            mul_busy <= 1'b0;
            mul_count <= '0;
            mul_idx <= '0;
            mul_product <= '0;
            for (i = 0; i < DEPTH; i = i + 1) begin
                rob_kind[i] <= K_NOP;
                rob_valid[i] <= 1'b0;
                rob_gen[i] <= 1'b0;
                rob_complete[i] <= 1'b0;
                rob_exec_started[i] <= 1'b0;
                rob_mem_need[i] <= 1'b0;
                rob_mem_done[i] <= 1'b0;
                rob_mem_issued[i] <= 1'b0;
                rob_mem_phase[i] <= 1'b0;
                rob_addr[i] <= '0;
                rob_mem_val[i] <= '0;
                rob_result_acc[i] <= '0;
                rob_result_mr[i] <= '0;
                rob_writes_acc[i] <= 1'b0;
                rob_writes_mr[i] <= 1'b0;
                rob_src_wait[i] <= 1'b0;
                rob_src_tag[i] <= '0;
                rob_src_is_mr[i] <= 1'b0;
                rob_src_val[i] <= '0;
                rob_branch_taken[i] <= 1'b0;
                rob_next_pc[i] <= '0;
            end
        end else begin
            if (!running && start) begin
                // A start pulse creates a new architectural context around
                // the image-loader supplied entry address.  ROB payloads do
                // not need clearing because valid bits are cleared below.
                running <= 1'b1;
                done <= 1'b0;
                fault <= 1'b0;
                acc <= 16'd0;
                mr <= 16'd0;
                pc <= entry;
                cycles <= 32'd0;
                retired <= 32'd0;
                rob_head <= '0;
                rob_tail <= '0;
                rob_count <= '0;
                issue_rr <= '0;
                rat_acc_valid <= 1'b0;
                rat_mr_valid <= 1'b0;
                front_block <= 1'b0;
                front_stop <= 1'b0;
                mem_busy <= 1'b0;
                mem_is_store <= 1'b0;
                mul_busy <= 1'b0;
                for (i = 0; i < DEPTH; i = i + 1) begin
                    rob_valid[i] <= 1'b0;
                    rob_complete[i] <= 1'b0;
                    rob_exec_started[i] <= 1'b0;
                    rob_mem_need[i] <= 1'b0;
                    rob_mem_done[i] <= 1'b0;
                    rob_mem_issued[i] <= 1'b0;
                    rob_src_wait[i] <= 1'b0;
                end
            end else if (running) begin
                cycles <= cycles + 1'b1;
                if (stop)
                    front_stop <= 1'b1;

                // Wake operands before an older completed ROB entry retires.
                // This is the result-forwarding path.  A consumer sees a
                // completed producer by its tag and copies the requested ACC
                // or MR result into rob_src_val.  Generation matching prevents
                // an old tag from matching a reused circular-buffer slot.
                for (i = 0; i < DEPTH; i = i + 1) begin
                    if (rob_valid[i] && rob_src_wait[i]) begin
                        dep_idx = rob_src_tag[i][IDXW-1:0];
                        if (rob_valid[dep_idx] &&
                            (rob_gen[dep_idx] == rob_src_tag[i][3]) &&
                            rob_complete[dep_idx]) begin
                            rob_src_wait[i] <= 1'b0;
                            if (rob_src_is_mr[i])
                                rob_src_val[i] <= rob_result_mr[dep_idx];
                            else
                                rob_src_val[i] <= rob_result_acc[dep_idx];
                        end
                    end
                end

                // Complete the external synchronous data access.  The fixed
                // delay is paired with the registered data-RAM interface in
                // fpga_cpu_top.  Indirect accesses first read a pointer, then
                // reuse this state machine for the pointed-to address.
                if (mem_busy) begin
                    if (mem_is_store) begin
                        rob_complete[mem_idx] <= 1'b1;
                        mem_busy <= 1'b0;
                        mem_is_store <= 1'b0;
`ifndef SYNTHESIS
                        $display("TRACE complete store rob=%0d cycle=%0d", mem_idx, cycles);
`endif
                    end else if (mem_wait != 0) begin
                        mem_wait <= mem_wait - 1'b1;
                    end else begin
                        mem_busy <= 1'b0;
                        if ((rob_kind[mem_idx] == K_LDIND || rob_kind[mem_idx] == K_STIND) &&
                            !rob_mem_phase[mem_idx]) begin
                            if (dq > RAM_LAST) begin
                                fault <= 1'b1;
                                running <= 1'b0;
                            end else begin
                                rob_addr[mem_idx] <= dq;
                                rob_mem_phase[mem_idx] <= 1'b1;
                                rob_mem_issued[mem_idx] <= 1'b0;
                                if (rob_kind[mem_idx] == K_STIND)
                                    rob_mem_done[mem_idx] <= 1'b1;
                            end
                        end else begin
                            rob_mem_val[mem_idx] <= dq;
                            rob_mem_done[mem_idx] <= 1'b1;
`ifndef SYNTHESIS
                            $display("TRACE memdone rob=%0d cycle=%0d", mem_idx, cycles);
`endif
                        end
                    end
                end

                // The multiplier is a separate, non-pipelined execution
                // resource.  Other ready instructions remain eligible while
                // it counts down, which is one source of useful reordering.
                if (mul_busy) begin
                    if (mul_count != 0)
                        mul_count <= mul_count - 1'b1;
                    else begin
                        mul_busy <= 1'b0;
                        rob_result_acc[mul_idx] <= mul_product[15:0];
                        rob_result_mr[mul_idx] <= mul_product[31:16];
                        rob_complete[mul_idx] <= 1'b1;
`ifndef SYNTHESIS
                        $display("TRACE muldone rob=%0d cycle=%0d", mul_idx, cycles);
`endif
                    end
                end

                // 结果只写入该指令自己的槽位，直到队头提交才更新 ACC/MR。
                if (issue) begin
                    issue_rr <= grant + 3'd1;
                    rob_exec_started[grant] <= 1'b1;
                    if (rob_kind[grant] == K_MPY) begin
                        mul_busy <= 1'b1;
                        mul_idx <= grant;
                        mul_count <= MUL_DELAY[3:0];
                        mul_product <= product;
                    end else begin
                        rob_complete[grant] <= 1'b1;
                        if (rob_writes_acc[grant]) rob_result_acc[grant] <= alu_result;
                        if (rob_kind[grant]==K_BRGE || rob_kind[grant]==K_JMP)
                            rob_branch_taken[grant] <= (rob_kind[grant]==K_JMP) || !rob_src_val[grant][15];
                    end
`ifndef SYNTHESIS
                    $display("TRACE issue rob=%0d kind=%0d cycle=%0d", grant, rob_kind[grant], cycles);
`endif
                end

                // Oldest-first memory scheduler.  A store is an ordering
                // barrier until it reaches the head, but a completed operand
                // read for MPY does not block younger loads while MPY runs.
                // `blocked` becomes true after the first unfinished store and
                // therefore stops later loads from observing RAM too early.
                if (!mem_busy) begin
                    sel = -1;
                    blocked = 0;
                    for (j = 0; j < DEPTH; j = j + 1) begin
                        scan_idx = (rob_head + j) & (DEPTH-1);
                        if (rob_valid[scan_idx]) begin
                            if ((sel == -1) && !blocked && rob_mem_need[scan_idx] &&
                                !rob_mem_done[scan_idx] && !rob_mem_issued[scan_idx] &&
                                (rob_kind[scan_idx] != K_STORE))
                                sel = scan_idx;
                            if ((rob_kind[scan_idx] == K_STORE || rob_kind[scan_idx] == K_STIND ||
                                 rob_kind[scan_idx] == K_STMR) &&
                                !rob_complete[scan_idx])
                                blocked = 1;
                        end
                    end
                    if (sel != -1) begin
                        if (rob_addr[sel] > RAM_LAST) begin
                            fault <= 1'b1;
                            running <= 1'b0;
                        end else begin
                            mem_busy <= 1'b1;
                            mem_is_store <= 1'b0;
                            mem_wait <= 2'd2;
                            mem_idx <= sel[IDXW-1:0];
                            mem_addr <= rob_addr[sel];
                            rob_mem_issued[sel] <= 1'b1;
`ifndef SYNTHESIS
                            $display("TRACE memissue rob=%0d addr=%h cycle=%0d", sel, rob_addr[sel], cycles);
`endif
                        end
                    end
                end

                // In-order commit.  Store data becomes externally visible
                // only here; ordinary results retain program-order state.
                // Branch resolution deliberately occurs at commit.  The
                // front end is stopped as soon as the branch enters the ROB,
                // avoiding speculative fetch recovery in this teaching core.
                if (rob_count != 0 && rob_valid[rob_head]) begin
                    if ((rob_kind[rob_head] == K_STORE || rob_kind[rob_head] == K_STIND ||
                         rob_kind[rob_head] == K_STMR) &&
                        !rob_complete[rob_head]) begin
                        if (!rob_src_wait[rob_head] &&
                            ((rob_kind[rob_head] != K_STIND) || rob_mem_done[rob_head]) &&
                            !mem_busy) begin
                            if (rob_addr[rob_head] > RAM_LAST) begin
                                fault <= 1'b1;
                                running <= 1'b0;
                            end else begin
                                mem_busy <= 1'b1;
                                mem_is_store <= 1'b1;
                                mem_idx <= rob_head;
                                mem_addr <= rob_addr[rob_head];
                            end
                        end
                    end else if (rob_complete[rob_head]) begin
                        if (rob_writes_acc[rob_head]) begin
                            acc <= rob_result_acc[rob_head];
                            if (rat_acc_valid && rat_acc_tag == {rob_gen[rob_head],rob_head})
                                rat_acc_valid <= 1'b0;
                        end
                        if (rob_writes_mr[rob_head]) begin
                            mr <= rob_result_mr[rob_head];
                            if (rat_mr_valid && rat_mr_tag == {rob_gen[rob_head],rob_head})
                                rat_mr_valid <= 1'b0;
                        end
                        pc <= rob_next_pc[rob_head];
                        if (rob_kind[rob_head] == K_BRGE || rob_kind[rob_head] == K_JMP) begin
                            front_block <= 1'b0;
                            pc <= target;
                        end
                        if (rob_kind[rob_head] == K_HALT) begin
                            running <= 1'b0;
                            done <= 1'b1;
                        end
                        rob_valid[rob_head] <= 1'b0;
                        rob_head <= rob_head + 1'b1;
                        rob_count <= rob_count - 1'b1;
                        retired <= retired + 1'b1;
`ifndef SYNTHESIS
                        $display("TRACE retire rob=%0d kind=%0d cycle=%0d", rob_head, rob_kind[rob_head], cycles);
`endif
                    end
                end

                // 未通过编码或镜像边界检查的指令不占用 ROB。
                if (invalid) begin
                    fault <= 1'b1;
                    running <= 1'b0;
                end else if (accept) begin
                    // The new tag is the *next* generation of this slot.
                    // The tag is written into the RAT after source capture.
                    alloc_tag = {~rob_gen[rob_tail],rob_tail};
                    rob_gen[rob_tail] <= ~rob_gen[rob_tail];
                    rob_valid[rob_tail] <= 1'b1;
                    rob_complete[rob_tail] <= 1'b0;
                    rob_exec_started[rob_tail] <= 1'b0;
                    rob_mem_done[rob_tail] <= 1'b0;
                    rob_mem_issued[rob_tail] <= 1'b0;
                    rob_mem_phase[rob_tail] <= 1'b0;
                    rob_addr[rob_tail] <= decode_arg;
                    rob_mem_val[rob_tail] <= '0;
                    rob_result_acc[rob_tail] <= '0;
                    rob_result_mr[rob_tail] <= '0;
                    rob_src_wait[rob_tail] <= 1'b0;
                    rob_src_is_mr[rob_tail] <= 1'b0;
                    rob_src_val[rob_tail] <= '0;
                    rob_branch_taken[rob_tail] <= 1'b0;
                    rob_next_pc[rob_tail] <= decode_next_pc;
                    // The following descriptor is copied from CBR.  No
                    // macro opcode reaches the OoO queue control path.
                    rob_kind[rob_tail] <= cbr_kind;
                    rob_mem_need[rob_tail] <= cbr_mem_need;
                    rob_writes_acc[rob_tail] <= cbr_write_acc;
                    rob_writes_mr[rob_tail] <= cbr_write_mr;
                    if (cbr_front_block) front_block <= 1'b1;
                    if (cbr_front_stop) front_stop <= 1'b1;
                    // Bind the old architectural version before changing
                    // the rename map.  LOAD/LDI/NOT do not consume ACC.
                    // A direct value is copied when no producer is live;
                    // otherwise the consumer waits for the producer tag.
                    if (cbr_src_sel == 2'd1) begin
                        if (rat_acc_valid) begin
                            rob_src_wait[rob_tail] <= 1'b1;
                            rob_src_tag[rob_tail] <= rat_acc_tag;
                        end else
                            rob_src_val[rob_tail] <= acc;
                    end else if (cbr_src_sel == 2'd2) begin
                        rob_src_is_mr[rob_tail] <= 1'b1;
                        if (rat_mr_valid) begin
                            rob_src_wait[rob_tail] <= 1'b1;
                            rob_src_tag[rob_tail] <= rat_mr_tag;
                        end else
                            rob_src_val[rob_tail] <= mr;
                    end
                    if (cbr_write_acc)
                        rat_acc_tag <= alloc_tag;
                    if (cbr_write_mr)
                        rat_mr_tag <= alloc_tag;
                    if (cbr_write_acc)
                        rat_acc_valid <= 1'b1;
                    if (cbr_write_mr)
                        rat_mr_valid <= 1'b1;
                    rob_tail <= rob_tail + 1'b1;
                    rob_count <= rob_count + 1'b1;
                end

                // Externally requested stop drains already accepted work.
                // `done` is asserted only when every accepted instruction has
                // either retired or been excluded by the front-end stop.
                if (front_stop && (rob_count == 0) && !fetch_pending && !decode_pending && !mem_busy && !mul_busy) begin
                    running <= 1'b0;
                    done <= 1'b1;
                end
            end
        end
    end
endmodule
