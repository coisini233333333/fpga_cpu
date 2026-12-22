`timescale 1ns/1ps
`default_nettype none

// Architectural differential test for both CPU profiles.  Generate the
// profile-specific include before compilation:
//   python tests/generate_cpu_vectors.py --seed 0x7020
// Then compile with -i build/differential_vectors and -d COURSE for
// cpu_course, or without that define for cpu_advanced.  The memory model is
// intentionally identical to the public synchronous RAM interface:
// iq<=mem[ia], dq<=mem[da], if(dw)mem[da]<=wd.
module tb_differential;
    localparam integer DATA_BASE = 16'h0080;
    localparam integer DATA_WORDS = 128;
    localparam integer MAX_CYCLES = 4000;

    logic clk = 1'b0;
    logic rst, start, stop;  // CPU复位、启动和停止激励
    logic [15:0] entry, limit;  // 入口字地址及取指上界
    logic running, done, fault;  // 被测CPU运行状态
    logic [15:0] acc, mr, pc, ia, da, wd, iq, dq;  // CPU寄存器快照及主存接口
    logic dw;  // 模拟RAM写使能
    logic [31:0] cycles, retired;  // 周期与提交计数
    logic [15:0] expected_acc, expected_mr, expected_pc;  // 参考模型寄存器预期值
    logic [31:0] expected_retired;
    logic [15:0] expected_data [0:DATA_WORDS-1];  // 参考模型数据内存预期值
    logic [15:0] image_words;
    integer case_index, data_index, errors;

`ifdef COURSE
    localparam string PROFILE_NAME = "course";
    logic [15:0] mem [0:255];  // 课程核模拟主存
    cpu_course dut (.step_enable(1'b1), .debug_front(), .debug_br(), .*);
`else
    localparam string PROFILE_NAME = "advanced";
    logic [15:0] imem [0:65535];  // 模拟指令存储器
    logic [15:0] dmem [0:65535];  // 模拟数据存储器
    cpu_advanced dut (.step_enable(1'b1), .debug_front(), .debug_rob(), .*);
`endif

    always #5 clk = ~clk;

    // Keep this process as the single source of RAM timing semantics.  No
    // combinational memory read or testbench-only bypass is introduced.
    // Plain `always` is intentional: iq/dq are also initialized by the
    // stimulus process, which is permitted for a testbench but not by the
    // single-writer restriction of always_ff.
    always @(posedge clk) begin
`ifdef COURSE
        iq <= mem[ia[7:0]];
        dq <= mem[da[7:0]];
        if (dw) mem[da[7:0]] <= wd;
`else
        iq <= imem[ia];
        dq <= dmem[da];
        if (dw) dmem[da] <= wd;
`endif
    end

    task automatic clear_memories;
        integer word_index;
        begin
`ifdef COURSE
            for (word_index = 0; word_index < 256; word_index = word_index + 1)
                mem[word_index] = 16'h0000;
`else
            // Generated cases only use the code region below 0080h and data
            // region 0080h..00FFh.  Keeping the modeled RAM sparse makes the
            // 64K advanced-profile test quick without weakening store checks.
            for (word_index = 0; word_index < 256; word_index = word_index + 1) begin
                imem[word_index] = 16'h0000;
                dmem[word_index] = 16'h0000;
            end
`endif
        end
    endtask

    // 每个向量都从同样的复位边界和单周期启动脉冲开始，保证状态不跨例泄漏。
    task automatic reset_and_start;
        begin
            rst = 1'b1; start = 1'b0; stop = 1'b0;
            repeat (3) @(posedge clk);
            @(negedge clk); rst = 1'b0;
            repeat (2) @(posedge clk);
            @(negedge clk); start = 1'b1;
            @(negedge clk); start = 1'b0;
        end
    endtask

    // 生成器只产生前向终止程序，因此超时代表实现没有取得应有进展。
    task automatic wait_for_terminal(input integer max_cycles);
        integer elapsed;
        begin
            elapsed = 0;
            while (!done && !fault && elapsed < max_cycles) begin
                @(posedge clk);
                elapsed = elapsed + 1;
            end
            if (elapsed >= max_cycles) begin
                $display("FAIL case=%0d timeout after %0d cycles", case_index, max_cycles);
                errors = errors + 1;
            end
        end
    endtask

    task automatic check_word(input logic [15:0] got, input logic [15:0] want,
                              input string what);
        begin
            if (got !== want) begin
                $display("FAIL case=%0d %0s got=%h want=%h", case_index, what, got, want);
                errors = errors + 1;
            end
        end
    endtask

    // 将寄存器、退休计数和整个数据窗口都与软件参考机的快照逐项比对。
    task automatic check_result;
        logic [15:0] actual_data;
        begin
            if (!done || fault || running) begin
                $display("FAIL case=%0d terminal done=%0b fault=%0b running=%0b",
                         case_index, done, fault, running);
                errors = errors + 1;
            end
            check_word(acc, expected_acc, "ACC");
            check_word(mr, expected_mr, "MR");
            check_word(pc, expected_pc, "PC");
            if (retired !== expected_retired) begin
                $display("FAIL case=%0d retired got=%0d want=%0d", case_index,
                         retired, expected_retired);
                errors = errors + 1;
            end
            // This exhaustively checks the generated data window, catching
            // both final values and unintended extra STORE/STIND/STMR writes.
            for (data_index = 0; data_index < DATA_WORDS; data_index = data_index + 1) begin
`ifdef COURSE
                actual_data = mem[DATA_BASE + data_index];
`else
                actual_data = dmem[DATA_BASE + data_index];
`endif
                if (actual_data !== expected_data[data_index]) begin
                    $display("FAIL case=%0d data[%h] got=%h want=%h", case_index,
                             DATA_BASE + data_index, actual_data, expected_data[data_index]);
                    errors = errors + 1;
                end
            end
        end
    endtask

`ifdef COURSE
`include "differential_course.svh"
`else
`include "differential_advanced.svh"
`endif

    initial begin
        rst = 1'b1; start = 1'b0; stop = 1'b0; entry = 16'h0000; limit = 16'h0000;
        iq = 16'h0000; dq = 16'h0000; errors = 0;
        for (case_index = 0; case_index < GENERATED_CASES; case_index = case_index + 1) begin
            setup_generated_case(case_index);
            entry = 16'h0000;
            limit = image_words;
            reset_and_start();
            wait_for_terminal(MAX_CYCLES);
            check_result();
        end
        if (errors == 0) begin
            $display("DIFFERENTIAL PASS profile=%0s cases=%0d", PROFILE_NAME, GENERATED_CASES);
            $finish;
        end else begin
            $display("DIFFERENTIAL FAIL errors=%0d", errors);
            $fatal(1);
        end
    end

    initial begin
        #(MAX_CYCLES * GENERATED_CASES * 12);
        $fatal(1, "differential global watchdog");
    end
endmodule

`default_nettype wire
