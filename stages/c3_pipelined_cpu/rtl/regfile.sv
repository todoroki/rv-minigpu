module regfile (
    input  logic        clk,
    input  logic        rst_n,
    input  logic [4:0]  rs1,
    input  logic [4:0]  rs2,
    output logic [31:0] rs1_data,
    output logic [31:0] rs2_data,
    input  logic        we,
    input  logic [4:0]  rd,
    input  logic [31:0] wdata
);
    logic [31:0] regs [31:1];

    // WB -> ID internal bypass
    assign rs1_data = (rs1 == 5'd0) ? 32'd0 :
                      (we && (rd == rs1)) ? wdata : regs[rs1];
    assign rs2_data = (rs2 == 5'd0) ? 32'd0 :
                      (we && (rd == rs2)) ? wdata : regs[rs2];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int i = 1; i < 32; i++) begin
                regs[i] <= 32'd0;
            end
        end else if (we && (rd != 5'd0)) begin
            regs[rd] <= wdata;
        end
    end
endmodule
