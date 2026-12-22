`timescale 1ns/1ps
// 板级集成顶层。
//
// 这里不解释或改变 CPU 的执行语义，只处理三件事：
//   1. 将异步复位和按键变成系统时钟域内的可靠控制信号。
//   2. 让加载器与 CPU 分时拥有主存 B 口。
//   3. 为课程核连接主存、装载器和调试接口。
module fpga_cpu_top #(
    parameter integer CLK_HZ=50000000,
    parameter integer BAUD=115200,
    parameter integer BUTTON_TICKS=CLK_HZ/50
)(
    input sys_clk,sys_rst_n,key_n,uart_rxd,  // 板级时钟、复位、按键和串口RX
    output uart_txd,  // 板级串口TX
    output [1:0] led,
    output reg [7:0] seg_n,
    output reg [7:0] seg_sel  // 数码管高有效位选
);
    // 外部复位可异步拉低。释放时经过两级触发器，避免复位撤销造成
    (* ASYNC_REG="TRUE" *) reg [1:0] reset_release=0;  // 两级复位释放同步
    always @(posedge sys_clk or negedge sys_rst_n)
        if(!sys_rst_n) reset_release<=0;
        else reset_release<={reset_release[0],1'b1};
    wire rst=!reset_release[1];  // 内部高有效复位
    // 案件消抖。
    (* ASYNC_REG="TRUE" *) reg [1:0] key_sync;  // 两级按键同步
    reg key_state;  // 消抖后的稳定电平
    reg [$clog2(BUTTON_TICKS+1)-1:0] debounce;  // 按键稳定计数
    reg button;  // 单拍按下脉冲
    always @(posedge sys_clk) begin
        key_sync<={key_sync[0],key_n};
        button<=0;
        if(rst) begin key_sync<=2'b11; key_state<=1; debounce<=0; end
        else if(key_sync[1]==key_state) debounce<=0;
        else if(debounce==BUTTON_TICKS-1) begin
            key_state<=key_sync[1]; debounce<=0; button<=!key_sync[1];
        end else debounce<=debounce+1'b1;
    end
    //uart：
    wire [7:0] rx_data,tx_data;  // UART与加载器的收发字节
    wire rx_valid,tx_valid,tx_ready;  // RX有效、TX有效和TX就绪
    // 用四舍五入得到每个 UART 比特的时钟数。50 MHz/115200 时为 434。
    uart_phy #(.TICKS((CLK_HZ+BAUD/2)/BAUD)) serial(
        .clk(sys_clk),.rst(rst),.rx(uart_rxd),.tx(uart_txd),
        .received(rx_data),.rx_valid(rx_valid),.send(tx_data),.tx_valid(tx_valid),.tx_ready(tx_ready)
    );
    wire [15:0] ia,da,wd,loader_addr,loader_wdata;  // CPU与加载器的RAM地址及写数据
    reg [15:0] iq,dq;  // A口及B口同步读回寄存器
    wire dw,loader_we,cpu_start,cpu_reset,cpu_stop,running,done,fault;  // RAM写使能、CPU控制和状态连线
    wire [15:0] entry,limit,acc,mr,pc;  // 入口、上界及CPU寄存器快照
    wire [31:0] cycles,retired;  // 周期数和提交数连线
    wire [3:0] run_state;  // 加载器运行状态
    //ram：
    // 课程核使用 256 个 16 位字。
    localparam AW=8;
    // 运行时 B 口只服务 CPU。其余状态由加载器装载、校验或读取 RAM。
    // 这种互斥避免下载器和运行中的程序同时写同一端口。
    wire [AW-1:0] port_b_addr=running ? da[AW-1:0] : loader_addr[AW-1:0];  // B口地址按运行状态选路
    wire port_b_we=running ? dw : loader_we;  // B口写使能按运行状态选路
    wire [15:0] port_b_data=running ? wd : loader_wdata;  // B口写数据按运行状态选路
    // A 口固定供 CPU 同步取指。B 口供 CPU 数据访存或加载器使用。
    // iq、dq 在请求后的下一个时钟有效，CPU 和加载器都按同步 BRAM 延迟取数。
    (* ram_style="block" *) reg [15:0] ram [0:(1<<AW)-1];  // 共享的16位字块RAM
    always @(posedge sys_clk) begin
        iq<=ram[ia[AW-1:0]];
        dq<=ram[port_b_addr];
        if(port_b_we) ram[port_b_addr]<=port_b_data;
    end
    wire debug_mode, debug_tick, debug_instruction_enable, debug_instruction_active;
    wire core_enable = !debug_mode || debug_tick || debug_instruction_enable ||
                       (button && !debug_instruction_active) || cpu_stop;
    wire [63:0] debug_front;
    wire [15:0] debug_br;

    // 独立于步进的扫描时钟，选位前留半个扫描周期消隐。
    localparam integer SCAN_HALF = CLK_HZ >= 8000 ? CLK_HZ/8000 : 1;
    reg [$clog2(SCAN_HALF+1)-1:0] scan_count;
    reg [1:0] scan_digit;
    reg scan_on;
    reg [15:0] display_acc;
    reg [6:0] seg_lit;
    always @(posedge sys_clk) begin
        if(rst || !debug_mode) begin
            scan_count<=0; scan_digit<=0; scan_on<=0; display_acc<=0;
        end else if(scan_count==SCAN_HALF-1) begin
            scan_count<=0;
            scan_on<=!scan_on;
            if(scan_on) begin
                scan_digit<=scan_digit+1'b1;
                if(scan_digit==3) display_acc<=acc;
            end
        end else scan_count<=scan_count+1'b1;
    end
    always @* begin
        // 七位从高到低对应 g 到 a，位选从左向右扫描。
        case ((display_acc >> (4*(3-scan_digit))) & 16'hf)
            0:seg_lit=7'h3f; 1:seg_lit=7'h06; 2:seg_lit=7'h5b; 3:seg_lit=7'h4f;
            4:seg_lit=7'h66; 5:seg_lit=7'h6d; 6:seg_lit=7'h7d; 7:seg_lit=7'h07;
            8:seg_lit=7'h7f; 9:seg_lit=7'h6f; 10:seg_lit=7'h77; 11:seg_lit=7'h7c;
            12:seg_lit=7'h39; 13:seg_lit=7'h5e; 14:seg_lit=7'h79;
            default:seg_lit=7'h71;
        endcase
        seg_n={1'b1,~seg_lit};
        seg_sel=debug_mode && scan_on ? (8'b1 << scan_digit) : 8'b0;
    end
    cpu_course core (
        .clk(sys_clk), .rst(rst|cpu_reset), .start(cpu_start), .stop(cpu_stop),
        .entry(entry), .limit(limit), .running(running), .done(done), .fault(fault),
        .acc(acc), .mr(mr), .pc(pc), .cycles(cycles), .retired(retired),
        .ia(ia), .da(da), .dw(dw), .wd(wd), .iq(iq), .dq(dq),
        .step_enable(core_enable), .debug_front(debug_front), .debug_br(debug_br)
    );
    image_loader #(.RX_TIMEOUT(CLK_HZ/10)) loader(
        .clk(sys_clk),.rst(rst),.button(button),.rx_data(rx_data),.rx_valid(rx_valid),
        .tx_data(tx_data),.tx_valid(tx_valid),.tx_ready(tx_ready),
        .ram_we(loader_we),.ram_addr(loader_addr),.ram_wdata(loader_wdata),.ram_rdata(dq),
        .cpu_start(cpu_start),.cpu_reset(cpu_reset),.cpu_stop(cpu_stop),.entry(entry),.limit(limit),
        .cpu_running(running),.cpu_done(done),.cpu_fault(fault),
        .acc(acc),.mr(mr),.pc(pc),.cycles(cycles),.retired(retired),.debug_front(debug_front),.debug_br(debug_br),
        .debug_mode(debug_mode),.debug_tick(debug_tick),
        .debug_instruction_enable(debug_instruction_enable),.debug_instruction_active(debug_instruction_active),.run_state(run_state)
    );
    // LED:
    assign led={run_state==5 || run_state==6 || run_state==8,
                run_state==3 || run_state==4 || run_state==6 || run_state==8};
endmodule

// 7020 参考板保持原来的物理端口集合。
module fpga_cpu_top_7020 (
    input sys_clk,sys_rst_n,key_n,uart_rxd,
    output uart_txd,
    output [1:0] led
);
    fpga_cpu_top soc(sys_clk,sys_rst_n,key_n,uart_rxd,uart_txd,led,,);
endmodule
