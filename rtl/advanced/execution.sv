`timescale 1ns/1ps
// 从轮转起点开始找第一个就绪项。三位加法自然模 8 环绕。
module cpu_advanced_issue(
    input logic [7:0] ready, input logic [2:0] first,
    output logic valid, output logic [2:0] slot
);
    always_comb begin
        valid = 0;
        slot = 0;
        for (integer n=0; n<8; n=n+1) begin
            if (!valid && ready[(first+n) & 7]) begin
                valid = 1;
                slot = first + n[2:0];
            end
        end
    end
endmodule

// BR 是获准发射的槽位保存的读数。乘积高低半部由同一提交动作更新。
module cpu_advanced_alu (
    input logic [4:0] kind,
    input logic [15:0] src, br, imm,
    output logic [15:0] result, output wire signed [31:0] product
);
    import advanced_pkg::*;
    assign product = $signed(src) * $signed(br);
    always_comb begin
        case (kind)
            K_LOAD,K_LDIND: result = br;
            K_LDI: result = imm;
            K_ADD: result = src + br;
            K_SUB: result = src - br;
            K_AND: result = src & br;
            K_OR:  result = src | br;
            K_NOT: result = ~br;
            K_SHR: result = src >> 1;
            K_SHL: result = src << 1;
            default: result = 0;
        endcase
    end
endmodule
