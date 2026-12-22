`timescale 1ns/1ps
// 串口协议级回归。这里驱动的是 UART 的每一位，不直接调用 image_loader，
// 因此可同时检查帧封装、COBS、CRC、镜像装载、按键启动与结果回传。
module tb_serial;
    localparam integer TICKS=16;
    reg clk=0,rst_n=0,key_n=1,rx=1;  // 时钟、低有效复位和按键，RX初始空闲
    wire tx;
    wire [1:0] led;
    wire [7:0] seg_n, seg_sel;
    fpga_cpu_top #(.CLK_HZ(1600000),.BAUD(100000),.BUTTON_TICKS(8))
    dut(clk,rst_n,key_n,rx,tx,led,seg_n,seg_sel);
    always #5 clk=~clk;
    // 第二个 UART 接收器只观察 DUT 的 TX，并把应答字节还原给测试平台。
    wire [7:0] observed;  // 测试端UART解出的字节
    wire observed_valid;  // 收到完整字节的脉冲
    wire unused;
    uart_phy #(.TICKS(TICKS)) monitor(clk,!rst_n,tx,unused,observed,observed_valid,8'b0,1'b0,);
    byte unsigned packet[0:271], encoded[0:274], incoming[0:274], reply[0:271];
    integer received=0;
    reg [31:0] session=32'h10203040;
    reg frame_ready=0;
    always @(posedge clk) if(observed_valid) begin
        if(observed==0) frame_ready<=1;
        else begin incoming[received]<=observed; received<=received+1; end
    end
    // 与主机和 FPGA 完全相同的 CRC-32 单字节迭代，供发送帧和检查应答共用。
    function automatic [31:0] step_crc(input [31:0] c,input [7:0] b);
        reg [31:0] x;
        begin
            x=c^{24'b0,b};
            repeat(8) x=(x>>1)^(x[0]?32'hedb88320:0);
            step_crc=x;
        end
    endfunction
    // LSB 先行的 8N1 发送器，采样点安排在负边沿以避开 DUT 的正边沿逻辑。
    task automatic uart_byte(input [7:0] data);
        @(negedge clk);
        rx=0; repeat(TICKS) @(negedge clk);
        for(integer k=0;k<8;k=k+1) begin rx=data[k]; repeat(TICKS) @(negedge clk); end
        rx=1; repeat(TICKS) @(negedge clk);
    endtask
    // 构造原始帧、COBS 编码、逐字节发送，再解码和核验同一命令的应答。
    // corrupt=1 只破坏帧 CRC，用于确认设备保持静默而非回传 NACK。
    task automatic exchange(input [7:0] cmd,input [15:0] seq,input [15:0] length,
                            input [7:0] expect_status,input bit corrupt=0);
        reg [31:0] crc;
        integer w, cp, code, r, d, run_length;
        begin
            packet[0]=1;packet[1]=cmd;
            {packet[5],packet[4],packet[3],packet[2]}=seq==0?32'b0:session;
            {packet[7],packet[6]}=seq;
            {packet[9],packet[8]}=length;
            crc=32'hffffffff;
            for(integer i=0;i<10+length;i=i+1) crc=step_crc(crc,packet[i]);
            {packet[13+length],packet[12+length],packet[11+length],packet[10+length]}=~crc^32'(corrupt);
            cp=0;w=1;code=1;
            for(integer i=0;i<14+length;i=i+1) begin
                if(packet[i]==0 || code==255) begin
                    encoded[cp]=8'(code);cp=w;w=w+1;code=1;
                    if(packet[i]!=0) begin encoded[w]=packet[i];w=w+1;code=2; end
                end else begin encoded[w]=packet[i];w=w+1;code=code+1; end
            end
            encoded[cp]=8'(code);
            for(integer i=0;i<w;i=i+1) uart_byte(encoded[i]);
            uart_byte(0);
            if(corrupt) begin
                repeat(1500) @(negedge clk);
                if(frame_ready) $fatal(1,"Bad CRC generated response");
            end else begin
                wait(frame_ready);
                @(negedge clk);
                r=0;d=0;
                while(r<received) begin
                    run_length=int'(incoming[r]);r=r+1;
                    for(integer i=1;i<run_length;i=i+1) begin reply[d]=incoming[r];r=r+1;d=d+1;end
                    if(run_length!=255 && r<received) begin reply[d]=0;d=d+1;end
                end
                crc=32'hffffffff;
                for(integer i=0;i<d-4;i=i+1) crc=step_crc(crc,reply[i]);
                if(d<16 || {reply[d-1],reply[d-2],reply[d-3],reply[d-4]}!==~crc)
                    $fatal(1,"Reply CRC/length failure cmd=%h",cmd);
                if(reply[1]!=(expect_status==0?8'h80:8'h81) || reply[10]!=cmd ||
                   reply[11]!=expect_status || {reply[7],reply[6]}!=seq)
                    $fatal(1,"Reply mismatch cmd=%h status=%h",cmd,reply[11]);
                frame_ready=0; received=0;
            end
        end
    endtask
    reg [31:0] image_checksum;
    reg [15:0] compiled_image[0:4095];
    integer words, offset, count, sequence_number;
    initial begin
        // 首段使用极小手工镜像，覆盖 HELLO、装载、重传、运行、读回和坏镜像。
        repeat(10) @(negedge clk);
        rst_n=1;
        repeat(10) @(negedge clk);
        exchange(1,0,0,0);
        if(reply[12]!=0 || reply[13]!=3) $fatal(1,"Wrong HELLO profile or capabilities");
        image_checksum=~step_crc(step_crc(step_crc(step_crc(step_crc(step_crc(
          32'hffffffff,8'h02),8'h02),8'h00),8'h07),8'hba),8'h13);
        {packet[11],packet[10]}=16'd0;
        {packet[13],packet[12]}=16'd3;
        {packet[17],packet[16],packet[15],packet[14]}=image_checksum;
        exchange(2,1,8,0);
        exchange(4,2,0,2);
        {packet[13],packet[12],packet[11],packet[10]}=32'd0;
        {packet[19],packet[18],packet[17],packet[16],packet[15],packet[14]}=48'h13ba07000202;
        exchange(3,3,10,0,1);
        exchange(3,3,10,0);
        exchange(3,3,10,0);
        exchange(4,4,0,0);
        exchange(4,4,0,0);
        exchange(5,5,0,0);
        if(reply[12]!=3) $fatal(1,"Expected ARMED");
        @(negedge clk); key_n=0; repeat(30) @(negedge clk); key_n=1;
        wait(dut.run_state==5);
        exchange(10,6,0,0);
        if(reply[12]!=5 || {reply[18],reply[17]}!=16'h13ba ||
           {reply[16],reply[15],reply[14],reply[13]}!=32'd1)
            $fatal(1,"Wrong result/run_id");
        {packet[11],packet[10]}=16'd2;
        exchange(6,7,2,0);
        if({reply[13],reply[12]}!=16'h13ba) $fatal(1,"Wrong RAM readback");
        // A valid transport frame can carry the wrong image data. BEGIN and
        // WRITE acknowledge, but the END readback must reject the image.
        session=32'h10203042;
        {packet[11],packet[10]}=16'd0;
        {packet[13],packet[12]}=16'd3;
        {packet[17],packet[16],packet[15],packet[14]}=image_checksum;
        exchange(2,1,8,0);
        {packet[13],packet[12],packet[11],packet[10]}=32'd0;
        {packet[19],packet[18],packet[17],packet[16],packet[15],packet[14]}=48'h13bb07000202;
        exchange(3,2,10,0);
        exchange(4,3,0,5);
        @(negedge clk); key_n=0; repeat(30) @(negedge clk); key_n=1;
        exchange(5,4,0,0);
        if(reply[12]!=8 || {reply[16],reply[15],reply[14],reply[13]}!=32'd1)
            $fatal(1,"Bad image accepted a start event");
        $display("PASS RAM readback and corrupt image start interlock");
        if($value$plusargs("COMPILED_WORDS=%d",words)) begin
            $readmemh("compiled_sum.mem",compiled_image,0,words-1);
            image_checksum=32'hffffffff;
            for(integer j=0;j<words;j=j+1)
                image_checksum=step_crc(step_crc(image_checksum,compiled_image[j][7:0]),compiled_image[j][15:8]);
            session=32'h10203041;
            {packet[11],packet[10]}=16'd0;
            {packet[13],packet[12]}=16'(words);
            {packet[17],packet[16],packet[15],packet[14]}=~image_checksum;
            exchange(2,1,8,0);
            sequence_number=2;
            for(offset=0;offset<words;offset=offset+count) begin
                count=words-offset>100?100:words-offset;
                {packet[13],packet[12],packet[11],packet[10]}=32'(offset*2);
                for(integer j=0;j<count;j=j+1)
                    {packet[15+j*2],packet[14+j*2]}=compiled_image[offset+j];
                exchange(3,16'(sequence_number),16'(4+count*2),0);
                sequence_number=sequence_number+1;
            end
            exchange(4,16'(sequence_number),0,0);
            @(negedge clk); key_n=0; repeat(30) @(negedge clk); key_n=1;
            wait(dut.run_state==5 || dut.run_state==6);
            exchange(10,16'(sequence_number+1),0,0);
            if(reply[12]!=5 || {reply[18],reply[17]}!=16'h13ba ||
               {reply[16],reply[15],reply[14],reply[13]}!=32'd2)
                $fatal(1,"Compiled C++ image produced wrong result/run_id");
            $display("PASS compiled C++ image over UART, button and result");
        end
        begin
            session=32'h10203045;
            image_checksum=~step_crc(step_crc(step_crc(step_crc(step_crc(step_crc(
              32'hffffffff,8'h02),8'h02),8'h00),8'h07),8'hba),8'h13);
            {packet[11],packet[10]}=16'd0;
            {packet[13],packet[12]}=16'd3;
            {packet[17],packet[16],packet[15],packet[14]}=image_checksum;
            exchange(2,1,8,0);
            {packet[13],packet[12],packet[11],packet[10]}=32'd0;
            {packet[19],packet[18],packet[17],packet[16],packet[15],packet[14]}=48'h13ba07000202;
            exchange(3,2,10,0);
            exchange(4,3,0,0);
            exchange(11,4,0,0);
            exchange(13,5,0,0);
            if (reply[19][4:0]!=0 || dut.cycles!=0) $fatal(1,"Debug start must pause at CAR 00");
            exchange(12,6,0,0);
            if (reply[19][4:0]!=1 || dut.cycles!=1) $fatal(1,"Wrong UART step");
            exchange(12,6,0,0);
            if (reply[19][4:0]!=1 || dut.cycles!=1) $fatal(1,"Retransmit stepped again");
            @(negedge clk); key_n=0; repeat(30) @(negedge clk); key_n=1;
            exchange(13,7,0,0);
            if (reply[19][4:0]!=2 || dut.cycles!=2) $fatal(1,"Wrong button step");
            exchange(15,8,0,0);
            if (reply[19][4:0]!=0 || dut.cycles!=6 || dut.retired!=1 || dut.acc!=16'h13ba ||
                {reply[28],reply[27]}!=16'h13ba)
                $fatal(1,"Instruction step from mid-instruction failed");
            exchange(15,8,0,0);
            if (dut.cycles!=6 || dut.retired!=1) $fatal(1,"Instruction retransmit stepped again");
            exchange(15,9,0,0);
            if (dut.running || dut.fault || dut.cycles!=10 || dut.retired!=2 || reply[12]!=5)
                $fatal(1,"HALT instruction step failed");
            sequence_number=10;
            repeat(2000) @(negedge clk);
            wait(seg_sel==8'h01);
            if(seg_n!=8'hf9) $fatal(1,"Wrong first ACC hex digit");
            exchange(13,16'(sequence_number),0,0);
            if({reply[14],reply[13]}!=16'h13ba) $fatal(1,"Wrong final debug snapshot");
            // 再装载同一镜像，验证恢复运行后也能读取最终 Watch。
            session=32'h10203046;
            {packet[11],packet[10]}=16'd0;
            {packet[13],packet[12]}=16'd3;
            {packet[17],packet[16],packet[15],packet[14]}=image_checksum;
            exchange(2,1,8,0);
            {packet[13],packet[12],packet[11],packet[10]}=32'd0;
            {packet[19],packet[18],packet[17],packet[16],packet[15],packet[14]}=48'h13ba07000202;
            exchange(3,2,10,0);
            exchange(4,3,0,0);
            exchange(11,4,0,0);
            exchange(14,5,0,0);
            wait(dut.run_state==5);
            exchange(13,6,0,0);
            if(reply[12]!=5 || {reply[14],reply[13]}!=16'h13ba)
                $fatal(1,"Wrong final debug snapshot after resume");
            $display("PASS course microstep, instruction step, retries, button, ACC display and resume");
        end
        $display("PASS serial bitstream protocol, CRC rejection, retry, press, result (course)");
        $finish;
    end
    initial begin #40000000; $fatal(1,"Watchdog"); end
endmodule
