`timescale 1ns/1ps

// 高级 CPU 的定向自检。两组 RAM 分开模拟取指端口与数据端口，每次读取都在
// 时钟后返回，写操作只经数据端口进行，以复现顶层推断 BRAM 的公开接口。
module tb_advanced;
    logic clk = 1'b0;
    logic rst, start, stop;
    logic [15:0] entry, limit;
    logic running, done, fault;
    logic [15:0] acc, mr, pc, ia, da, wd, iq, dq;
    logic dw;
    logic [31:0] cycles, retired;
    logic [15:0] imem [0:65535];
    logic [15:0] dmem [0:65535];
    integer k;
    integer errors;
    // 下面几项是乱序见证程序的观测记录，而非 DUT 的控制输入。
    logic saw_young_mem_during_mul;
    logic watch_reorder;
    logic [31:0] observed_retired;
    integer expected_commit_slot;
    integer issue_second_mpy_cycle;
    integer issue_young_load_cycle;
    logic seen_second_mpy;
    logic seen_young_load;
    logic commit_order_bad;

    // 微程序控制器见证。高级核仍然允许多个 ROB 项同时执行，但每一条
    // 宏指令必须进入 CAR=05..1F 的控制存储器行，并在 CAR=01 由锁存的
    // 控制字建立 ROB 项。该检查刻意观察控制字的输出，而不是根据最终 ACC
    // 值推测微程序是否真的参与了控制。
    logic micro_watch;
    logic micro_fault_seen;
    logic micro_order_bad;
    integer micro_dispatches;
    integer micro_allocations;
    integer micro_expected_index;

    always #5 clk = ~clk;
    // This is a testbench process (rather than synthesizable sequential RTL),
    // so a plain always block permits initialization in the stimulus process.
    always @(posedge clk) begin
        iq <= imem[ia];
        dq <= dmem[da];
        if (dw)
            dmem[da] <= wd;
        if (dut.mul_busy && (dut.rob_mem_done[3] || dut.rob_complete[3]))
            saw_young_mem_during_mul <= 1'b1;
        // In the strengthened witness ROB[2] is an older MPY dependent on
        // ROB[1], while ROB[3] is a younger independent LOAD.  Rising
        // exec_started events are the scheduler's actual issue events.
        if (watch_reorder) begin
            if (!seen_second_mpy && dut.rob_exec_started[2]) begin
                seen_second_mpy <= 1'b1;
                issue_second_mpy_cycle <= cycles;
            end
            if (!seen_young_load && dut.rob_exec_started[3]) begin
                seen_young_load <= 1'b1;
                issue_young_load_cycle <= cycles;
            end
            if (retired != observed_retired) begin
                if (((dut.rob_head + 7) & 7) != expected_commit_slot) begin
                    $display("FAIL retirement order slot=%0d expected=%0d", ((dut.rob_head + 7) & 7), expected_commit_slot);
                    commit_order_bad <= 1'b1;
                end
                expected_commit_slot <= expected_commit_slot + 1;
                observed_retired <= retired;
            end
        end
        if (micro_watch) begin
            // 05..15 are opcode-specific CM entries.  16 is the common
            // MBR-to-IR/dispatch row, while 1F is the illegal-opcode row.
            if (((dut.car >= 5'h05) && (dut.car <= 5'h15)) ||
                (dut.car == 5'h1f))
                micro_dispatches <= micro_dispatches + 1;
            // The control-buffer register is loaded by an opcode-specific CM
            // row; CAR=01 consumes that stable control word to allocate one ROB
            // entry.  These K_* values match cpu_advanced's public ISA map.
            if (dut.accept) begin
                if (dut.car !== 5'd1 || dut.cbr_valid !== 1'b1)
                    $fatal(1,"ROB accepted without a valid CBR");
                micro_allocations <= micro_allocations + 1;
                case (micro_expected_index)
                    0: if (dut.cbr_kind != 5'd14 || !dut.cbr_write_acc || dut.cbr_mem_need)
                           micro_order_bad <= 1'b1; // LDI
                    1: if (dut.cbr_kind != 5'd1 || dut.cbr_write_acc || dut.cbr_mem_need)
                           micro_order_bad <= 1'b1; // STORE16 writes only at commit
                    2: if (dut.cbr_kind != 5'd2 || !dut.cbr_write_acc || !dut.cbr_mem_need)
                           micro_order_bad <= 1'b1; // LOAD16
                    3: if (dut.cbr_kind != 5'd3 || !dut.cbr_write_acc || !dut.cbr_mem_need)
                           micro_order_bad <= 1'b1; // ADD16
                    4: if (dut.cbr_kind != 5'd7 || dut.cbr_write_acc || dut.cbr_mem_need)
                           micro_order_bad <= 1'b1; // HALT
                    default: micro_order_bad <= 1'b1;
                endcase
                micro_expected_index <= micro_expected_index + 1;
            end
            if (dut.cbr_fault)
                micro_fault_seen <= 1'b1;
        end
    end

    cpu_advanced dut (.*);

    // 用到的程序和数据地址均低于 512，清理这一区域即可保证例子彼此隔离。
    task automatic clear_mem;
        begin
            for (k = 0; k < 512; k = k + 1) begin
                imem[k] = 16'h0000;
                dmem[k] = 16'h0000;
            end
        end
    endtask

    // 产生同步复位和单周期 start 脉冲。正常程序均从 entry=0 开始。
    task automatic boot;
        begin
            @(negedge clk);
            rst = 1'b1; start = 1'b0; stop = 1'b0;
            repeat (2) @(negedge clk);
            rst = 1'b0;
            @(negedge clk);
            start = 1'b1;
            @(negedge clk);
            start = 1'b0;
        end
    endtask

    // 将“卡住”和“执行到非法指令”的报告分开，便于先从波形判断故障类别。
    task automatic wait_done(input integer max_cycles);
        integer n;
        begin
            n = 0;
            while (!done && !fault && n < max_cycles) begin
                @(posedge clk);
                n = n + 1;
            end
            if (n == max_cycles) begin
                $display("FAIL timeout after %0d cycles", max_cycles);
                errors = errors + 1;
            end
            if (fault) begin
                $display("FAIL core fault pc=%h cycles=%0d", pc, cycles);
                errors = errors + 1;
            end
        end
    endtask

    // Unlike wait_done, this task treats a sticky illegal-instruction fault
    // as the expected terminal event.
    task automatic wait_fault(input integer max_cycles);
        integer n;
        begin
            n = 0;
            while (!fault && !done && n < max_cycles) begin
                @(posedge clk);
                n = n + 1;
            end
            if (!fault || done) begin
                $display("FAIL expected microprogram fault done=%0b fault=%0b", done, fault);
                errors = errors + 1;
            end
        end
    endtask

    // 四态比较可发现未初始化的 X，而不是把 X 当成普通的数值不匹配。
    task automatic expect16(input [15:0] got, input [15:0] want, input [8*32-1:0] what);
        begin
            if (got !== want) begin
                $display("FAIL %0s got=%h want=%h", what, got, want);
                errors = errors + 1;
            end else
                $display("PASS %0s = %h", what, got);
        end
    endtask

    initial begin
        rst = 1'b0; start = 1'b0; stop = 1'b0;
        entry = 16'd0; limit = 16'd64; iq = '0; dq = '0;
        errors = 0;
        saw_young_mem_during_mul = 1'b0;
        watch_reorder = 1'b0;
        observed_retired = 0;
        expected_commit_slot = 0;
        issue_second_mpy_cycle = -1;
        issue_young_load_cycle = -1;
        seen_second_mpy = 1'b0;
        seen_young_load = 1'b0;
        commit_order_bad = 1'b0;
        micro_watch = 1'b0;
        micro_fault_seen = 1'b0;
        micro_order_bad = 1'b0;
        micro_dispatches = 0;
        micro_allocations = 0;
        micro_expected_index = 0;

        // Microprogrammed front-end witness.  The five instructions exercise
        // immediate, memory write, memory read, ACC arithmetic and HALT.
        // CAR must issue a CM dispatch and a CM-controlled allocation for
        // every macro instruction while the back end remains unchanged.
        clear_mem();
        imem[0]=16'h9000; imem[1]=16'h0003; // LDI 3
        imem[2]=16'h8100; imem[3]=16'h0100; // STORE16 0100
        imem[4]=16'h8200; imem[5]=16'h0100; // LOAD16 0100
        imem[6]=16'h8300; imem[7]=16'h0100; // ADD16 0100
        imem[8]=16'h0700;                    // HALT
        boot();
        micro_watch = 1'b1;
        wait_done(600);
        @(negedge clk);
        micro_watch = 1'b0;
        expect16(acc, 16'h0006, "microprogram final ACC");
        expect16(dmem[16'h100], 16'h0003, "microprogram STORE16");
        if ((micro_dispatches != 5) || (micro_allocations != 5) ||
            (micro_expected_index != 5) || micro_order_bad) begin
            $display("FAIL CM/CAR dispatch=%0d allocation=%0d sequence=%0d bad=%0b",
                     micro_dispatches, micro_allocations, micro_expected_index, micro_order_bad);
            errors = errors + 1;
        end else
            $display("PASS CM/CAR dispatch and control-word allocation witness");

        // An illegal opcode must enter the CM fault row.  This confirms that
        // validation is a microprogrammed control action instead of a side
        // effect hidden in the scheduler.
        clear_mem();
        micro_fault_seen = 1'b0;
        imem[0] = 16'h0900;
        boot();
        micro_watch = 1'b1;
        wait_fault(200);
        @(negedge clk);
        micro_watch = 1'b0;
        if (!micro_fault_seen) begin
            $display("FAIL illegal opcode did not traverse CM fault control word");
            errors = errors + 1;
        end else
            $display("PASS CM fault control-word witness");

        // 只在仿真中将 LOAD 执行行的操作字段替换为 NOT。指令字保持
        // 0264，若后端又自行译码 opcode，结果会是 1234 而非 EDCB。
        clear_mem();
        imem[0]=16'h0264; imem[1]=16'h0700; dmem[100]=16'h1234;
        boot();
        for (integer t=0; t<20 && dut.car!=5'h06; t=t+1) @(negedge clk);
        if (dut.car !== 5'h06) $fatal(1,"Missing LOAD microaddress");
        force dut.frontend.cm_kind = 5'd11;
        @(negedge clk);
        release dut.frontend.cm_kind;
        // 连续禁止三拍分配，CBR 和操作数应一直稳定，ROB 仍为空。
        force dut.ready = 1'b0;
        repeat (3) begin
            @(negedge clk);
            if (dut.car !== 1 || dut.cbr_kind !== 11 || dut.decode_arg !== 100 ||
                dut.cbr_valid !== 1 || dut.rob_count !== 0 || dut.accept !== 0)
                $fatal(1,"CBR changed while stalled");
        end
        release dut.ready;
        wait_done(100);
        expect16(acc,16'hedcb,"CM override and CBR stall");
        if (retired !== 2) $fatal(1,"Duplicated ROB allocation");

        // A truncated extension and a malformed HALT must both fault before retirement.
        limit=1;
        imem[0]=16'h9000;
        boot();
        wait_fault(50);
        if (retired !== 0) $fatal(1,"Truncated LDI retired");
        imem[0]=16'h0701;
        boot();
        wait_fault(50);
        if (retired !== 0) $fatal(1,"Malformed HALT retired");
        limit=64;
        $display("PASS truncated second word and HALT reserved bits");

        // Extended ISA coverage: direct, indirect, ALU, MPY/MR, branches.
        clear_mem();
        imem[0]=16'h9000; imem[1]=16'h0005; // LDI 5
        imem[2]=16'h8100; imem[3]=16'h0100; // STORE16 0100
        imem[4]=16'h9000; imem[5]=16'h0003;
        imem[6]=16'h8300; imem[7]=16'h0100;
        imem[8]=16'h8400; imem[9]=16'h0100;
        imem[10]=16'h8a00; imem[11]=16'h0101;
        imem[12]=16'h8b00; imem[13]=16'h0102;
        imem[14]=16'h8c00; imem[15]=16'h0103;
        imem[16]=16'h8800; imem[17]=16'h0104;
        imem[18]=16'h9300; imem[19]=16'h0105;
        imem[20]=16'h8200; imem[21]=16'h0100;
        imem[22]=16'h9200; imem[23]=16'h0106;
        imem[24]=16'h9100; imem[25]=16'h0106;
        imem[26]=16'h8500; imem[27]=16'h001e;
        imem[28]=16'h0700; // skipped
        imem[30]=16'h8600; imem[31]=16'h0022;
        imem[32]=16'h0700; // skipped
        imem[34]=16'h0700;
        dmem[16'h101]=16'h000f; dmem[16'h102]=16'h0010;
        dmem[16'h103]=16'h00f0; dmem[16'h104]=16'h0002;
        dmem[16'h106]=16'h0107;
        boot();
        wait_done(1200);
        expect16(acc, 16'h0005, "extended final ACC");
        expect16(mr, 16'hffff, "extended MPY high MR");
        expect16(dmem[16'h100], 16'h0005, "STORE16");
        expect16(dmem[16'h105], 16'hffff, "STMR");
        expect16(dmem[16'h107], 16'h0005, "STIND");

        // Legacy one-word instructions, including the documented NOT/shift
        // convention and a not-taken conditional branch.
        clear_mem();
        imem[0]=16'h0280; imem[1]=16'h0381; imem[2]=16'h0482;
        imem[3]=16'h0a83; imem[4]=16'h0b84; imem[5]=16'h0c85;
        imem[6]=16'h0d00; imem[7]=16'h0e00; imem[8]=16'h0186;
        imem[9]=16'h0286; imem[10]=16'h0887; imem[11]=16'h050d;
        imem[12]=16'h060e; imem[13]=16'h0700; imem[14]=16'h0700;
        dmem[16'h80]=16'h0003; dmem[16'h81]=16'h0002; dmem[16'h82]=16'h0001;
        dmem[16'h83]=16'h000f; dmem[16'h84]=16'h0010; dmem[16'h85]=16'h00f0;
        dmem[16'h87]=16'h0002;
        boot();
        wait_done(1000);
        expect16(acc, 16'hfe1c, "legacy MPY low ACC");
        expect16(mr, 16'hffff, "legacy MPY high MR");
        expect16(dmem[16'h86], 16'hff0e, "legacy STORE");

        // Strong deterministic OoO witness.  The second MPY is older but
        // depends on the first MPY; the young LOAD/ADD must issue before that
        // older dependent MPY, yet all slots must retire in program order.
        clear_mem();
        saw_young_mem_during_mul = 1'b0;
        watch_reorder = 1'b0;
        observed_retired = 0;
        expected_commit_slot = 0;
        issue_second_mpy_cycle = -1;
        issue_young_load_cycle = -1;
        seen_second_mpy = 1'b0;
        seen_young_load = 1'b0;
        commit_order_bad = 1'b0;
        imem[0]=16'h0264; // LOAD 100 -> ACC=2
        imem[1]=16'h0865; // MPY 101, long latency, ACC=6
        imem[2]=16'h0866; // older dependent MPY 102, ACC=24
        imem[3]=16'h0267; // younger independent LOAD 103
        imem[4]=16'h0368; // ADD 104, dependent on young LOAD
        imem[5]=16'h0700;
        dmem[16'h64]=16'h0002; dmem[16'h65]=16'h0003;
        dmem[16'h66]=16'h0004; dmem[16'h67]=16'h0007; dmem[16'h68]=16'h0005;
        boot();
        watch_reorder = 1'b1;
        wait_done(1000);
        @(negedge clk);
        watch_reorder = 1'b0;
        expect16(acc, 16'h000c, "OoO final ACC");
        if (!saw_young_mem_during_mul) begin
            $display("FAIL OoO witness: young LOAD did not complete during MPY");
            errors = errors + 1;
        end else
            $display("PASS OoO witness: young LOAD completed while MPY busy");
        if (!seen_young_load || !seen_second_mpy ||
            !(issue_young_load_cycle < issue_second_mpy_cycle)) begin
            $display("FAIL OoO issue ordering young_load=%0d older_second_mpy=%0d", issue_young_load_cycle, issue_second_mpy_cycle);
            errors = errors + 1;
        end else
            $display("PASS OoO issue ordering young_load=%0d < older_second_mpy=%0d", issue_young_load_cycle, issue_second_mpy_cycle);
        if (commit_order_bad || expected_commit_slot != 6) begin
            $display("FAIL ordered retirement witness commits=%0d bad=%0b", expected_commit_slot, commit_order_bad);
            errors = errors + 1;
        end else
            $display("PASS ordered retirement witness slots 0..5");

        // Exercise STOP at different fetch/decode/branch retirement phases.
        for (integer phase = 0; phase < 16; phase = phase + 1) begin
            clear_mem();
            imem[0] = 16'h8600; // JMP16 0
            imem[1] = 16'h0000;
            boot();
            repeat (phase) @(negedge clk);
            stop = 1'b1;
            wait_done(64);
            @(negedge clk);
            if (running || !done || fault) begin
                $display("FAIL STOP at phase %0d", phase);
                errors = errors + 1;
            end
        end

        if (errors == 0) begin
            $display("ALL ADVANCED TESTS PASSED");
            $finish;
        end else begin
            $display("ADVANCED TESTS FAILED: %0d errors", errors);
            $fatal(1);
        end
    end
endmodule
