`timescale 1ns/1ps
// 板级集成顶层。
//
// 这里不解释或改变 CPU 的执行语义，只处理三件事：
//   1. 将异步复位和按键变成系统时钟域内的可靠控制信号。
//   2. 让加载器与 CPU 分时拥有主存 B 口。
//   3. 在 elaboration 时选择课程核或高级核，其他板级接口保持一致。
module fpga_cpu_top #(
    parameter bit ADVANCED=1,
    parameter integer CLK_HZ=50000000,
    parameter integer BAUD=115200,
    parameter integer BUTTON_TICKS=CLK_HZ/50
)(
    input sys_clk,sys_rst_n,key_n,uart_rxd,
    output uart_txd,
    output [1:0] led
);
    // 外部复位可异步拉低。释放时经过两级触发器，避免复位撤销造成
    // 不同寄存器在相邻时钟进入工作态。
    (* ASYNC_REG="TRUE" *) reg [1:0] reset_release=0;
    always @(posedge sys_clk or negedge sys_rst_n)
        if(!sys_rst_n) reset_release<=0;
        else reset_release<={reset_release[0],1'b1};
    wire rst=!reset_release[1];
    // KEY2 来自板外按键，先同步，再以连续 BUTTON_TICKS 个稳定采样消抖。
    // button 仅在确认“按下”时保持一个 clk 的高电平，供加载器从 ARMED 启动。
    (* ASYNC_REG="TRUE" *) reg [1:0] key_sync;
    reg key_state;
    reg [$clog2(BUTTON_TICKS+1)-1:0] debounce;
    reg button;
    always @(posedge sys_clk) begin
        key_sync<={key_sync[0],key_n};
        button<=0;
        if(rst) begin key_sync<=2'b11; key_state<=1; debounce<=0; end
        else if(key_sync[1]==key_state) debounce<=0;
        else if(debounce==BUTTON_TICKS-1) begin
            key_state<=key_sync[1]; debounce<=0; button<=!key_sync[1];
        end else debounce<=debounce+1'b1;
    end

    wire [7:0] rx_data,tx_data;
    wire rx_valid,tx_valid,tx_ready;
    // 用四舍五入得到每个 UART 比特的时钟数。50 MHz/115200 时为 434。
    uart_phy #(.TICKS((CLK_HZ+BAUD/2)/BAUD)) serial(
        .clk(sys_clk),.rst(rst),.rx(uart_rxd),.tx(uart_txd),
        .received(rx_data),.rx_valid(rx_valid),.send(tx_data),.tx_valid(tx_valid),.tx_ready(tx_ready)
    );
    wire [15:0] ia,da,wd,loader_addr,loader_wdata;
    reg [15:0] iq,dq;
    wire dw,loader_we,cpu_start,cpu_reset,cpu_stop,running,done,fault;
    wire [15:0] entry,limit,acc,mr,pc;
    wire [31:0] cycles,retired;
    wire [3:0] run_state;
    // 课程核使用 256 个 16 位字，高级核使用 64K 个 16 位字。
    localparam AW=ADVANCED?16:8;
    // 运行时 B 口只服务 CPU。其余状态由加载器装载、校验或读取 RAM。
    // 这种互斥避免下载器和运行中的程序同时写同一端口。
    wire [AW-1:0] port_b_addr=running ? da[AW-1:0] : loader_addr[AW-1:0];
    wire port_b_we=running ? dw : loader_we;
    wire [15:0] port_b_data=running ? wd : loader_wdata;
    // A 口固定供 CPU 同步取指。B 口供 CPU 数据访存或加载器使用。
    // iq、dq 在请求后的下一个时钟有效，CPU 和加载器都按同步 BRAM 延迟取数。
    (* ram_style="block" *) reg [15:0] ram [0:(1<<AW)-1];
    always @(posedge sys_clk) begin
        iq<=ram[ia[AW-1:0]];
        dq<=ram[port_b_addr];
        if(port_b_we) ram[port_b_addr]<=port_b_data;
    end
    // 两个核的端口契约一致，选择在综合展开期完成，运行中不会切换。
    generate if(ADVANCED) begin : advanced
        cpu_advanced core(sys_clk,rst|cpu_reset,cpu_start,cpu_stop,entry,limit,
            running,done,fault,acc,mr,pc,cycles,retired,ia,da,dw,wd,iq,dq);
    end else begin : course
        cpu_course core(sys_clk,rst|cpu_reset,cpu_start,cpu_stop,entry,limit,
            running,done,fault,acc,mr,pc,cycles,retired,ia,da,dw,wd,iq,dq);
    end endgenerate
    image_loader #(.ADVANCED(ADVANCED),.RX_TIMEOUT(CLK_HZ/10)) loader(
        .clk(sys_clk),.rst(rst),.button(button),.rx_data(rx_data),.rx_valid(rx_valid),
        .tx_data(tx_data),.tx_valid(tx_valid),.tx_ready(tx_ready),
        .ram_we(loader_we),.ram_addr(loader_addr),.ram_wdata(loader_wdata),.ram_rdata(dq),
        .cpu_start(cpu_start),.cpu_reset(cpu_reset),.cpu_stop(cpu_stop),.entry(entry),.limit(limit),
        .cpu_running(running),.cpu_done(done),.cpu_fault(fault),
        .acc(acc),.mr(mr),.pc(pc),.cycles(cycles),.retired(retired),.run_state(run_state)
    );
    // LED[1] 表示已结束但存在错误，LED[0] 表示可启动、运行中或错误。
    // 具体软件状态码见 docs/WIRE_V1.md。
    assign led={run_state==5 || run_state==6 || run_state==8,
                run_state==3 || run_state==4 || run_state==6 || run_state==8};
endmodule
