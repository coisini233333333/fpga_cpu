`timescale 1ns/1ps
// UART 镜像加载器与运行控制器。
//
// 该模块是上位机和 CPU 之间的事务边界。它接收一帧 COBS/CRC 包，按协议把
// 程序写入 RAM，回读验证后启动核心，并将寄存器快照封装为 UART 回复。
// 所有 RAM 地址都是“16 位字地址”，WRITE_BLOCK 的 offset 则是字节地址。
module image_loader #(parameter integer RX_TIMEOUT=500000)(
    input clk,rst,button,  // 时钟、复位与启动按键
    input [7:0] rx_data,input rx_valid,  // UART接收字节及有效脉冲
    output [7:0] tx_data,output tx_valid,input tx_ready,  // UART回复字节与发送握手
    output reg ram_we,output reg [15:0] ram_addr,ram_wdata,input [15:0] ram_rdata,  // 主存B口读写接口
    output reg cpu_start,cpu_reset,cpu_stop,output reg [15:0] entry,limit,  // 装载器发出的CPU控制与地址范围
    input cpu_running,cpu_done,cpu_fault,  // CPU运行、完成及故障反馈
    input [15:0] acc,mr,pc,input [31:0] cycles,retired,  // CPU已提交状态与运行计数
    input [63:0] debug_front,
    input [15:0] debug_br,
    output reg debug_mode, debug_tick,
    output wire debug_instruction_enable, debug_instruction_active,
    output reg [3:0] run_state  // 镜像和程序运行状态
);
    // 运行状态会被 STATUS/RESULT 返回，并且驱动顶层 LED。
    localparam [3:0] IDLE=0, LOADING=1, VERIFYING=2, ARMED=3,
                     RUNNING=4, DONE=5, FAULT=6, STOPPED=7, ERROR=8;
    // phase 负责单帧的收、解码、执行和回包。run_state 描述一次程序运行的
    // 生命周期，两者独立，因而可以在 ARMED/RUNNING/DONE 等状态下查询 STATUS。
    typedef enum logic [4:0] {
        RX, CODE, COPY, DECODE_END, PRECHECK, CHECK_CRC, HANDLE, WRITE,
        READ_WAIT, READ_CRC, GET_READ, GET_READ_DATA,
        REPLY, CRC_REPLY, ENC_INIT, ENCODE, ENC_FINISH, SEND_REPLY, DEBUG_WAIT, DEBUG_SNAPSHOT, DEBUG_INSTRUCTION
    } phase_t;
    phase_t phase;
    reg [31:0] debug_retired;
    // 完成一条指令后立即撤销使能，下一条指令停在取指边界。
    assign debug_instruction_active = phase==DEBUG_INSTRUCTION;
    assign debug_instruction_enable = debug_instruction_active && cpu_running && retired==debug_retired;
    // 最大 payload 为 256 字节。数组额外容纳协议头、CRC 和 COBS 膨胀。
    reg [7:0] encoded_rx [0:271], frame [0:269];  // UART原始编码帧与解码帧缓冲
    reg [7:0] raw_reply [0:63], encoded_tx [0:65];  // 回复原始帧与编码发送缓冲
    reg [8:0] enc_len, src_pos, dst_pos, frame_len, rem_bytes, crc_pos;  // COBS解码与CRC扫描计数和下标
    reg insert_zero, overflow, pending_button;  // 补零、接收溢出和延迟按键标志
    reg [31:0] timeout_count, crc, image_crc, session_id, run_id;  // 接收超时、CRC及会话和运行编号
    reg [16:0] written_bytes;  // 镜像累计写入字节数
    wire [16:0] image_bytes={limit,1'b0};
    wire [15:0] payload_len={frame[9],frame[8]};
    wire [15:0] seq={frame[7],frame[6]};
    wire [31:0] request_session={frame[5],frame[4],frame[3],frame[2]};
    wire [31:0] offset={frame[13],frame[12],frame[11],frame[10]};
    wire [15:0] requested_entry={frame[11],frame[10]};
    wire [15:0] requested_limit={frame[13],frame[12]};
    wire [7:0] command=frame[1];
    reg [15:0] last_seq;  // 最近受理的请求序号
    reg accepted_request;  // 本次请求是否已受理
    reg [31:0] last_request_crc;  // 最近请求的CRC，重传比对用
    reg [7:0] last_status, response_status;  // 缓存状态与本次回复状态
    reg [8:0] wr_pos;  // 写块数据在帧内的字节索引
    reg [15:0] read_index;  // 镜像回读的主存字地址
    reg [6:0] response_len, tx_pos, tx_len, enc_read, enc_write, code_pos;  // 回复长度及编码和发送索引
    reg [7:0] code_value;  // 当前COBS块的码字长度
    reg [15:0] read_result;  // 单字读取结果
    reg [6:0] response_size;  // 回复载荷长度
    reg [7:0] response_extra [0:18];  // 回复附加字段缓冲
    integer i;
    // CRC-32/ISO-HDLC 的逐字节更新。发送和接收都采用相同的初值与按位多项式。
    function automatic [31:0] update_crc(input [31:0] initial_crc,input [7:0] octet);
        reg [31:0] x;
        integer b;
        begin
            x=initial_crc^{24'b0,octet};
            for(b=0;b<8;b=b+1) x=(x>>1)^(x[0]?32'hedb88320:32'b0);
            update_crc=x;
        end
    endfunction
    // RAM 回读校验按小端字节序累计每个 16 位字。
    wire [31:0] word_crc=update_crc(update_crc(crc,ram_rdata[7:0]),ram_rdata[15:8]);
    assign tx_valid=phase==SEND_REPLY;
    assign tx_data=encoded_tx[tx_pos];
    always @* begin  // 按命令组合生成回复字段
        response_size=2;
        for(integer j=0;j<19;j=j+1) response_extra[j]=0;
        if(response_status==0) begin
            case(command)
                1: begin response_size=4; response_extra[0]=0; response_extra[1]=8'h03; end
                5,10: begin
                    response_size=21;
                    response_extra[0]={4'b0,run_state};
                    {response_extra[4],response_extra[3],response_extra[2],response_extra[1]}=run_id;
                    {response_extra[6],response_extra[5]}=acc;
                    {response_extra[8],response_extra[7]}=mr;
                    {response_extra[10],response_extra[9]}=pc;
                    {response_extra[14],response_extra[13],response_extra[12],response_extra[11]}=cycles;
                    {response_extra[18],response_extra[17],response_extra[16],response_extra[15]}=retired;
                end
                12,13,15: begin
                    response_size=21;
                    response_extra[0]={4'b0,run_state};
                    {response_extra[2],response_extra[1]}=acc;
                    {response_extra[4],response_extra[3]}=mr;
                    {response_extra[6],response_extra[5]}=pc;
                    for(integer j=0;j<8;j=j+1) response_extra[7+j]=debug_front[8*j+:8];
                    {response_extra[16],response_extra[15]}=debug_br;
                    response_extra[17]={3'b0,debug_mode,cpu_fault,cpu_done,cpu_running,1'b0};
                    response_extra[18]=cycles[7:0];
                end
                6: begin response_size=4; {response_extra[1],response_extra[0]}=read_result; end
                default: ;
            endcase
        end
    end
    // 失败也经过正常 REPLY 路径，主机可按状态码报告或重发。
    task automatic fail(input [7:0] code);
        begin response_status<=code; phase<=REPLY; end
    endtask
    // 仅在 ARMED 状态由 RUN 命令或消抖按键调用。cpu_start 是一个时钟脉冲。
    task automatic launch;
        begin
            cpu_start<=1;
            cpu_stop<=0;
            run_id<=run_id+1'b1;
            run_state<=RUNNING;
        end
    endtask
    always @(posedge clk) begin  // 接收、装载与回复状态推进
        cpu_start<=0;
        debug_tick<=0;
        cpu_reset<=0;
        ram_we<=0;
        if(rst) begin
            phase<=RX;
            run_state<=IDLE;
            enc_len<=0;
            overflow<=0;
            pending_button<=0;
            timeout_count<=0;
            session_id<=0;
            last_seq<=0;
            last_request_crc<=0;
            last_status<=0;
            run_id<=0;
            entry<=0;
            limit<=0;
            debug_mode<=0;
            debug_retired<=0;
            cpu_stop<=0;
            written_bytes<=0;
            ram_addr<=0;
        end else begin
            // 按键在处理串口帧时到达则暂存，回到 RX 后仍可启动已校验镜像。
            if(run_state!=ARMED) pending_button<=0;
            else if(button) pending_button<=1;
            if(run_state==RUNNING && !cpu_start) begin
                if(cpu_fault) run_state<=FAULT;
                else if(cpu_done) run_state<=cpu_stop?STOPPED:DONE;
                else if(cpu_stop && !cpu_running) run_state<=STOPPED;
            end
            case(phase)
                // RX 收集一个零字节终止的 COBS 编码帧。超时或溢出丢弃局部帧，
                // 不改变已装载的程序和当前 CPU 状态。
                RX: begin
                    if(rx_valid) begin
                        timeout_count<=0;
                        if(rx_data==0) begin
                            if(enc_len!=0 && !overflow) begin
                                src_pos<=0; dst_pos<=0; phase<=CODE;
                            end else begin enc_len<=0; overflow<=0; end
                        end else if(enc_len<272 && !overflow) begin
                            encoded_rx[enc_len]<=rx_data;
                            enc_len<=enc_len+1'b1;
                        end else overflow<=1;
                    end else if(enc_len!=0 || overflow) begin
                        if(timeout_count==RX_TIMEOUT-1) begin
                            enc_len<=0; overflow<=0; timeout_count<=0;
                        end else timeout_count<=timeout_count+1'b1;
                    end else if((button || pending_button) && run_state==ARMED) begin
                        pending_button<=0;
                        launch();
                    end
                end
                // CODE/COPY 是串行实现的 COBS 解码器，避免在 FPGA 内引入大组合逻辑。
                CODE: begin
                    if(src_pos==enc_len) phase<=DECODE_END;
                    else if(encoded_rx[src_pos]==0 ||
                        {1'b0,src_pos}+{2'b0,encoded_rx[src_pos]}> {1'b0,enc_len}) begin
                        phase<=RX; enc_len<=0;
                    end else begin
                        rem_bytes<={1'b0,encoded_rx[src_pos]}-1'b1;
                        insert_zero<=encoded_rx[src_pos]!=255;
                        src_pos<=src_pos+1'b1;
                        phase<=COPY;
                    end
                end
                COPY: begin
                    if(rem_bytes!=0 || (insert_zero && src_pos<enc_len)) begin
                        if(dst_pos>=270) begin phase<=RX; enc_len<=0; end
                        else begin
                            frame[dst_pos]<=rem_bytes!=0?encoded_rx[src_pos]:8'b0;
                            dst_pos<=dst_pos+1'b1;
                            if(rem_bytes!=0) begin
                                src_pos<=src_pos+1'b1; rem_bytes<=rem_bytes-1'b1;
                            end else phase<=CODE;
                        end
                    end else phase<=CODE;
                end
                DECODE_END: begin
                    frame_len<=dst_pos; enc_len<=0; phase<=PRECHECK;
                end
                // 先检查长度和版本，再花多个时钟计算 CRC，非法帧静默丢弃。
                PRECHECK: begin  // 检查帧头和帧长
                    if(frame_len<14 || frame[0]!=1 || payload_len>256 ||
                        frame_len!=payload_len+16'd14) phase<=RX;
                    else begin crc<=32'hffffffff; crc_pos<=0; phase<=CHECK_CRC; end
                end
                CHECK_CRC: begin  // 逐字节计算并比较帧CRC
                    if(crc_pos<frame_len-9'd4) begin
                        crc<=update_crc(crc,frame[crc_pos]); crc_pos<=crc_pos+1'b1;
                    end else if({frame[crc_pos+3],frame[crc_pos+2],frame[crc_pos+1],frame[crc_pos]}!=~crc) phase<=RX;
                    else begin
                        accepted_request<=0; response_status<=0; phase<=HANDLE;
                    end
                end
                // HANDLE 执行已经通过帧 CRC 的命令。last_seq/last_request_crc 让
                // 上位机可以安全重发最近一条已接收的请求，不会重复写 RAM 或重启 CPU。
                HANDLE: begin
                    if(command==1 && payload_len==0) phase<=REPLY;
                    else if(request_session==session_id && session_id!=0 && seq==last_seq) begin
                        if(crc!=last_request_crc) fail(8'd4);
                        else begin response_status<=last_status; phase<=REPLY; end
                    end else if(command==2 && request_session!=0 && request_session!=session_id && seq==1) begin
                        if(payload_len!=8 || requested_limit==0 ||
                          requested_limit>(16'd256) || requested_entry>=requested_limit ||
                          run_state==RUNNING) fail(8'd1);
                        else begin
                            session_id<=request_session; accepted_request<=1;
                            run_state<=LOADING; debug_mode<=0; written_bytes<=0; cpu_stop<=0; cpu_reset<=1;
                            entry<=requested_entry; limit<=requested_limit;
                            image_crc<={frame[17],frame[16],frame[15],frame[14]};
                            phase<=REPLY;
                        end
                    end else if(request_session!=session_id || session_id==0 || seq==0 ||
                        last_seq==16'hffff || seq!=last_seq+16'd1) fail(8'd4);
                    else begin
                        accepted_request<=1;
                        case(command)
                            3: if(run_state!=LOADING || payload_len<6 || payload_len[0] ||
                                offset!={15'b0,written_bytes} ||
                                {1'b0,written_bytes}+{2'b0,payload_len}-18'd4>{1'b0,image_bytes}) fail(8'd2);
                            else begin wr_pos<=14; phase<=WRITE; end
                            4: if(run_state!=LOADING || payload_len!=0 || written_bytes!=image_bytes) fail(8'd2);
                            else begin
                                run_state<=VERIFYING; read_index<=0; ram_addr<=0;
                                last_request_crc<=crc; crc<=32'hffffffff; phase<=READ_WAIT;
                            end
                            5,10: if(payload_len!=0) fail(8'd2); else phase<=REPLY;
                            6: if(payload_len!=2 || run_state==RUNNING || run_state==LOADING ||
                                requested_entry>=(16'd256)) fail(8'd2);
                            else begin ram_addr<=requested_entry; phase<=GET_READ; end
                            7: if(payload_len==0 && run_state==ARMED) begin launch(); phase<=REPLY; end
                            else fail(8'd1);
                            8: if(payload_len==0 && run_state==RUNNING) begin cpu_stop<=1; phase<=REPLY; end
                            else fail(8'd1);
                            9: if(payload_len==0) begin
                                cpu_reset<=1; cpu_stop<=0; debug_mode<=0; run_state<=IDLE; phase<=REPLY;
                            end else fail(8'd2);
                            11: if(payload_len==0 && run_state==ARMED) begin
                                debug_mode<=1; launch(); phase<=REPLY;
                            end else fail(8'd1);
                            12: if(payload_len==0 && debug_mode && cpu_running && !cpu_stop) begin
                                debug_tick<=1; phase<=DEBUG_WAIT;
                            end else fail(8'd1);
                            13: if(payload_len==0 && (debug_mode || !cpu_running))
                                phase<=REPLY;
                            else fail(8'd1);
                            14: if(payload_len==0 && debug_mode && cpu_running) begin
                                debug_mode<=0; phase<=REPLY;
                            end else fail(8'd1);
                            15: if(payload_len==0 && debug_mode && cpu_running && !cpu_stop) begin
                                debug_retired<=retired; phase<=DEBUG_INSTRUCTION;
                            end else fail(8'd1);
                            default: fail(8'd3);
                        endcase
                    end
                end
                // 连续两个小端字节合为一个 RAM 字。written_bytes 以字节累计，
                // 其 [16:1] 正好是当前写入的字地址。
                WRITE: begin  // 每拍按小端拼接一个16位字
                    ram_we<=1;
                    ram_addr<=written_bytes[16:1];
                    ram_wdata<={frame[wr_pos+1'b1],frame[wr_pos]};
                    written_bytes<=written_bytes+17'd2;
                    wr_pos<=wr_pos+9'd2;
                    if(wr_pos+9'd2==frame_len-9'd4) phase<=REPLY;
                end
                // 同步 BRAM 的数据在地址给出后的下一拍到达，READ_WAIT 专门吸收
                // 这一级延迟，READ_CRC 再把 ram_rdata 纳入镜像 CRC。
                READ_WAIT: phase<=READ_CRC;  // 等待同步主存返回当前字
                READ_CRC: begin  // 将回读字纳入镜像CRC
                    crc<=word_crc;
                    if(read_index+16'd1==limit) begin
                        crc<=last_request_crc;
                        if(~word_crc==image_crc) begin run_state<=ARMED; phase<=REPLY; end
                        else begin run_state<=ERROR; fail(8'd5); end
                    end else begin
                        read_index<=read_index+1'b1; ram_addr<=read_index+1'b1; phase<=READ_WAIT;
                    end
                end
                GET_READ: phase<=GET_READ_DATA;
                GET_READ_DATA: begin read_result<=ram_rdata; phase<=REPLY; end
                // 回复头回显原会话号与序号，payload 起始两字节是请求命令和状态码。
                // 等步进时钟沿执行完，再读取快照并组帧。
                DEBUG_INSTRUCTION: if(!debug_instruction_enable) phase<=DEBUG_SNAPSHOT;
                DEBUG_WAIT: phase<=DEBUG_SNAPSHOT;
                DEBUG_SNAPSHOT: phase<=REPLY;
                REPLY: begin
                    if(accepted_request) begin
                        last_seq<=seq; last_request_crc<=crc; last_status<=response_status;
                    end
                    raw_reply[0]<=1; raw_reply[1]<=response_status==0?8'h80:8'h81;
                    for(i=2;i<8;i=i+1) raw_reply[i]<=frame[i];
                    raw_reply[8]<={1'b0,response_size}; raw_reply[9]<=0;
                    raw_reply[10]<=command; raw_reply[11]<=response_status;
                    for(i=0;i<19;i=i+1) raw_reply[12+i]<=response_extra[i];
                    response_len<=7'd10+response_size;
                    crc<=32'hffffffff; crc_pos<=0; phase<=CRC_REPLY;
                end
                CRC_REPLY: begin
                    if(crc_pos<response_len) begin
                        crc<=update_crc(crc,raw_reply[crc_pos[5:0]]); crc_pos<=crc_pos+1'b1;
                    end else begin
                        {raw_reply[response_len+3],raw_reply[response_len+2],
                         raw_reply[response_len+1],raw_reply[response_len]}<=~crc;
                        phase<=ENC_INIT;
                    end
                end
                // 发送前对“回复头+负载+CRC”进行 COBS 编码，末尾补零作为帧边界。
                ENC_INIT: begin
                    enc_read<=0; enc_write<=1; code_pos<=0; code_value<=1; phase<=ENCODE;
                end
                ENCODE: begin
                    if(enc_read==response_len+7'd4) phase<=ENC_FINISH;
                    else begin
                        enc_read<=enc_read+1'b1; enc_write<=enc_write+1'b1;
                        if(raw_reply[enc_read]==0) begin
                            encoded_tx[code_pos]<=code_value; code_pos<=enc_write; code_value<=1;
                        end else begin
                            encoded_tx[enc_write]<=raw_reply[enc_read]; code_value<=code_value+1'b1;
                        end
                    end
                end
                ENC_FINISH: begin
                    encoded_tx[code_pos]<=code_value; encoded_tx[enc_write]<=0;
                    tx_len<=enc_write; tx_pos<=0; phase<=SEND_REPLY;
                end
                SEND_REPLY: if(tx_ready) begin  // 每次UART就绪推进一字节
                    if(tx_pos==tx_len) phase<=RX;
                    else tx_pos<=tx_pos+1'b1;
                end
                default: phase<=RX;
            endcase
        end
    end
endmodule
