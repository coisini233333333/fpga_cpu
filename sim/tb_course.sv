`timescale 1ns / 1ps

// 课程版 CPU 的端到端回归。每个小程序直接写入 256 字主存，然后通过
// 与顶层一致的同步双读端口启动内核，检查停机状态、寄存器和存储器结果。
module tb_course;
    logic clk = 1'b0;
    logic rst, start, stop;  // CPU复位、启动和停止激励
    logic [15:0] entry, limit;  // 入口字地址及取指上界
    logic running, done, fault;  // 被测CPU运行状态
    logic [15:0] acc, mr, pc, ia, da, wd, iq, dq;  // CPU寄存器快照及主存接口
    logic [31:0] cycles, retired;  // 周期与提交计数
    logic dw;  // 模拟RAM写使能
    logic [15:0] mem [0:255];  // 课程核模拟主存
    int tests;

    cpu_course dut (.step_enable(1'b1), .debug_front(), .debug_br(), .*);
    always #5 clk = ~clk;

    // Exact contract expected by cpu_course: both read ports are synchronous;
    // RAM data is returned after a rising edge and a data write shares port B.
    always_ff @(posedge clk) begin
        iq <= mem[ia[7:0]];
        dq <= mem[da[7:0]];
        if (dw) mem[da[7:0]] <= wd;
    end

    // 所有断言都带上仿真时间，便于在波形中定位失败的那一个时钟。
    task automatic check(input bit condition, input string what);
        if (!condition) $fatal(1, "FAIL: %s at t=%0t", what, $time);
    endtask

    // 每个测试独立装载程序，避免前一例写回的结果成为下一例的输入。
    task automatic clear_mem;
        for (int k = 0; k < 256; k++) mem[k] = 16'h0000;
    endtask

    // 覆盖同步复位的保持和释放过程，随后留出两个周期清空 RAM 读返回寄存器。
    task automatic reset_cpu;
        rst = 1'b1; start = 1'b0; stop = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk); rst = 1'b0;
        repeat (2) @(posedge clk);
    endtask

    // entry 和 limit 是 CPU 的装载边界。循环只等终态，超时由外层看门狗处理。
    task automatic run_image(input logic [15:0] image_words);
        int n;
        @(negedge clk);
        entry = 16'h0000; limit = image_words; start = 1'b1;
        @(negedge clk); start = 1'b0;
        // The 1..100 sum deliberately exercises the multi-cycle synchronous
        // memory microprogram roughly 3.6k cycles; retain a bounded timeout
        // without treating normal progress as a deadlock.
        for (n = 0; n < 10000; n = n + 1) begin
            @(posedge clk);
            if (done || fault) n = 10000;
        end
        check(!running, "CPU stopped");
    endtask

    initial begin
        rst = 1'b1; start = 1'b0; stop = 1'b0;
        entry = 16'h0000; limit = 16'h0000; tests = 0;

        // Sum 1 through 100.  Result 5050=13BA, final counter is FFFF.
        clear_mem();
        mem[0]=16'h02f0; mem[1]=16'h01f3; mem[2]=16'h02f1; mem[3]=16'h01f4;
        mem[4]=16'h02f4; mem[5]=16'h03f3; mem[6]=16'h01f4; mem[7]=16'h02f3;
        mem[8]=16'h04f2; mem[9]=16'h01f3; mem[10]=16'h0504; mem[11]=16'h0700;
        mem['hf0]=16'd100; mem['hf1]=16'd0; mem['hf2]=16'd1;
        reset_cpu(); run_image(16'd12);
        check(done && !fault, "sum halts normally");
        check(mem['hf4] == 16'h13ba, "sum result M[F4]=5050");
        check(mem['hf3] == 16'hffff, "sum counter terminates at FFFF");
        tests++;

        // Signed multiply checks both halves of MR:ACC.
        clear_mem(); mem[0]=16'h02f0; mem[1]=16'h08f1; mem[2]=16'h0700;
        mem['hf0]=16'hfffa; mem['hf1]=16'd5;
        reset_cpu(); run_image(16'd3);
        check(done && !fault && acc==16'hffe2 && mr==16'hffff, "-6 * 5 = FFFF:FFE2");
        tests++;

        clear_mem(); mem[0]=16'h02f0; mem[1]=16'h08f1; mem[2]=16'h0700;
        mem['hf0]=16'hfffa; mem['hf1]=16'hfffb;
        reset_cpu(); run_image(16'd3);
        check(done && !fault && acc==16'h001e && mr==16'h0000, "-6 * -5 = 0000:001E");
        tests++;

        // Branches skip illegal opcodes; direct JMP skips a second one.  The
        // remaining sequence covers AND, OR, NOT(M[X]), and logical shifts.
        clear_mem();
        mem[0]=16'h02f0; mem[1]=16'h0503; mem[2]=16'h0900; mem[3]=16'h0af1;
        mem[4]=16'h0bf2; mem[5]=16'h0cf3; mem[6]=16'h0d00; mem[7]=16'h0e00;
        mem[8]=16'h01f4; mem[9]=16'h060b; mem[10]=16'h0900; mem[11]=16'h0700;
        // Positive input keeps JMPGEZ taken while preserving the AND result.
        mem['hf0]=16'h25a5; mem['hf1]=16'h0f0f; mem['hf2]=16'h00f0; mem['hf3]=16'h1234;
        reset_cpu(); run_image(16'd12);
        check(done && !fault && mem['hf4] == 16'hedca, "logic, shifts, JMP/JMPGEZ result");
        tests++;

        // Undefined opcode is a sticky fault, not a normal completion.
        clear_mem(); mem[0]=16'h0900;
        reset_cpu(); run_image(16'd1);
        check(fault && !done && !running, "undefined opcode faults");
        repeat (3) @(posedge clk);
        check(fault && !done, "fault sticky until restart");
        tests++;

        $display("COURSE CPU ALL TESTS PASSED (%0d tests)", tests);
        $finish;
    end

    initial begin
        #200000; $fatal(1, "course CPU watchdog");
    end
endmodule
