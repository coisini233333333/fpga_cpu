`timescale 1ns/1ps
`default_nettype none
// 只向课程核提供讲义定义的 256 个字。取指、数据读取和写回共享同一主存。
// 机器字直接摘自讲义，避免汇编器和 RTL 的同一处错误相互抵消。
module tb_course_isa;
    logic clk = 0, rst = 1, start = 0, stop = 0;  // 初始保持复位，等待测试激励
    logic [15:0] entry = 0, limit = 256;
    wire running, done, fault, dw;
    wire [15:0] acc, mr, pc, ia, da, wd;
    wire [31:0] cycles, retired;
    logic [15:0] iq, dq;
    logic [15:0] ram [0:255];  // 共享双端口模拟主存
    integer stores;  // 捕获有效主存写入次数
    cpu_course dut (.step_enable(1'b1), .debug_front(), .debug_br(), .*);
    always #10 clk = ~clk;
    always @(posedge clk) begin
        iq <= ram[ia[7:0]];
        dq <= ram[da[7:0]];
        if (rst) stores <= 0;
        else if (running) begin
            if (ia[15:8] !== 0 || da[15:8] !== 0)
                $fatal(1, "Address outside course RAM ia=%h da=%h", ia, da);
            if (dw) begin
                ram[da[7:0]] <= wd;
                stores <= stores + 1;
            end
        end
    end

    task automatic execute(input integer instructions, input integer writes);
        begin
            rst = 1;
            repeat (3) @(negedge clk);
            rst = 0;
            start = 1;
            @(negedge clk);
            start = 0;
            for (integer n = 0; n < 20000 && !done && !fault; n = n+1)
                @(negedge clk);
            if (done !== 1 || fault !== 0 || running !== 0 ||
                retired !== instructions || stores !== writes)
                $fatal(1,"Unexpected termination pc=%h retired=%d stores=%d",pc,retired,stores);
        end
    endtask

    task automatic multiply(input integer a, input integer b);
        integer product;
        begin
            product = a*b;
            ram[0]=16'h02a0; ram[1]=16'h08a1; ram[2]=16'h01a2; ram[3]=16'h0700;
            ram['ha0]=a[15:0]; ram['ha1]=b[15:0]; ram['ha2]='x;
            execute(4,1);
            if ({mr,acc} !== product || ram['ha2] !== product[15:0])
                $fatal(1,"MPY %d * %d returned %h:%h",a,b,mr,acc);
            $display("PASS MPY %0d * %0d = %0d",a,b,product);
        end
    endtask

    initial begin
        // 101 次循环，每次 7 条。起始 4 条和末尾 HALT 合计 712 条。
        ram[0]=16'h02a0; ram[1]=16'h01a4; ram[2]=16'h02a2; ram[3]=16'h01a3;
        ram[4]=16'h02a4; ram[5]=16'h03a3; ram[6]=16'h01a4; ram[7]=16'h02a3;
        ram[8]=16'h04a1; ram[9]=16'h01a3; ram[10]=16'h0504; ram[11]=16'h0700;
        ram['ha0]=0; ram['ha1]=1; ram['ha2]=100;
        execute(712,204);
        if (ram['ha4] !== 5050 || ram['ha3] !== 16'hffff ||
            acc !== 16'hffff || pc !== 12 || mr !== 0) $fatal(1,"Course sum failed");
        $display("PASS course sum M[A4]=5050 ACC=FFFF cycles=%0d",cycles);
        // 验收波形只保留这一段完整的课程求和程序。独立 plusarg 避免后续
        // 乘法和逻辑运算子测试混入同一份 WDB。
        if ($test$plusargs("ACCEPTANCE_ONLY")) begin
            $display("PASS acceptance-only complete program trace");
            $finish;
        end
        multiply(6,5);
        multiply(-6,5);
        multiply(-6,-5);
        multiply(-32768,-32768);

        // NOT M[A0], AND, OR, 逻辑右移、左移、无条件跳过非法字。
        ram[0]=16'h0ca0; ram[1]=16'h0aa1; ram[2]=16'h0ba2; ram[3]=16'h0d00;
        ram[4]=16'h01a3; ram[5]=16'h0e00; ram[6]=16'h0608; ram[7]=16'h0900;
        ram[8]=16'h0700; ram['ha0]=16'hff00; ram['ha1]=15; ram['ha2]=16'h8000;
        execute(8,1);
        if (ram['ha3] !== 16'h4007 || acc !== 16'h800e || pc !== 9)
            $fatal(1,"Logic, shift or JMP failed");
        $display("PASS all 13 legacy opcodes on course core");
        $finish;
    end
endmodule
`default_nettype wire
