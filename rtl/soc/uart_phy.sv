`timescale 1ns/1ps
// 8N1 UART 物理层。
// 接口在字节层握手。接收完成时 rx_valid 脉冲一个 clk，发送端仅在
// tx_ready 为高时接收 send/tx_valid 组合，因此上层无需了解逐位时序。
module uart_phy #(parameter integer TICKS=434)(
    input clk, rst, rx, output reg tx,  // 时钟、复位及串行收发引脚
    output reg [7:0] received, output reg rx_valid,  // 已接收字节及单拍有效标志
    input [7:0] send, input tx_valid, output tx_ready  // 发送字节及有效与就绪握手
);
    localparam W=$clog2(TICKS+1);
    // UART RX 与 clk 异步。两级同步器只处理亚稳态风险，位中心采样由
    // 后续 receiving/rx_timer 状态机完成。
    (* ASYNC_REG="TRUE" *) reg rx_meta, rx_sync;  // RX两级时钟域同步
    reg [W-1:0] rx_timer, tx_timer;  // RX采样与TX位宽倒计时
    reg [3:0] rx_bit, tx_left;  // RX当前位序与TX剩余位数
    reg [7:0] shift_in;  // RX字节移位缓冲
    reg [9:0] shift_out;  // TX串行移位缓冲
    reg receiving;  // RX帧进行中
    // tx_left 为待输出的起始位、8 数据位和停止位总数。
    assign tx_ready = tx_left == 0;  // 发送端空闲时接收下一字节
    always @(posedge clk) begin
        rx_meta <= rx;
        rx_sync <= rx_meta;
        rx_valid <= 0;
        if (rst) begin
            receiving <= 0;
            rx_timer <= 0;
            rx_bit <= 0;
            tx <= 1;
            tx_timer <= 0;
            tx_left <= 0;
        end else begin
            // 接收机先看到起始位低电平，再等半个比特确认仍为低，随后每一位
            // 在中心位置采样。rx_bit=9 是停止位，只有停止位为高才报告字节有效。
            if (!receiving) begin
                if (!rx_sync) begin
                    receiving <= 1;
                    rx_timer <= TICKS/2-1;
                    rx_bit <= 0;
                end
            end else if (rx_timer != 0) rx_timer <= rx_timer-1'b1;
            else begin
                rx_timer <= TICKS-1;
                rx_bit <= rx_bit+1'b1;
                if (rx_bit == 0 && rx_sync) receiving <= 0;
                if (rx_bit >= 1 && rx_bit <= 8)
                    shift_in <= {rx_sync,shift_in[7:1]};
                if (rx_bit == 9) begin
                    received <= shift_in;
                    rx_valid <= rx_sync;
                    receiving <= 0;
                end
            end
            // 发送移位寄存器最低位先发。装载格式为 stop、stop、data、start，
            // 多出的高位 1 使移位结束后线路继续保持空闲高电平。
            if (tx_ready) begin
                if (tx_valid) begin
                    tx <= 0;
                    shift_out <= {1'b1,1'b1,send};
                    tx_left <= 10;
                    tx_timer <= TICKS-1;
                end
            end else if (tx_timer != 0) tx_timer <= tx_timer-1'b1;
            else begin
                tx <= shift_out[0];
                shift_out <= {1'b1,shift_out[9:1]};
                tx_left <= tx_left-1'b1;
                tx_timer <= TICKS-1;
            end
        end
    end
endmodule
