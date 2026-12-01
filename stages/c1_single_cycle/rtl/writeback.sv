module writeback (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        halt,
    input  logic [4:0]  rs1,
    input  logic [4:0]  rs2,
    input  logic [4:0]  rd,
    input  logic        rd_we,
    input  logic [1:0]  wb_sel,
    input  logic [31:0] alu_result,
    input  logic [31:0] load_data,
    input  logic [31:0] pc_plus_4,
    output logic [31:0] rs1_data,
    output logic [31:0] rs2_data,
    output logic [4:0]  commit_rd,
    output logic [31:0] commit_wdata
);
    logic [31:0] regs [31:1];
    logic [31:0] wb_data;

    always_comb begin
        unique case (wb_sel)
            2'd0:    wb_data = alu_result;
            2'd1:    wb_data = load_data;
            2'd2:    wb_data = pc_plus_4;
            default: wb_data = 32'd0;
        endcase
    end

    assign rs1_data = (rs1 == 5'd0) ? 32'd0 : regs[rs1];
    assign rs2_data = (rs2 == 5'd0) ? 32'd0 : regs[rs2];

    assign commit_rd    = (rd_we && (rd != 5'd0)) ? rd : 5'd0;
    assign commit_wdata = (rd_we && (rd != 5'd0)) ? wb_data : 32'd0;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int i = 1; i < 32; i++) begin
                regs[i] <= 32'd0;
            end
        end else if (!halt && rd_we && (rd != 5'd0)) begin
            regs[rd] <= wb_data;
        end
    end
endmodule
