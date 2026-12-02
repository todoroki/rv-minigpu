module fetch (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        halt,
    input  logic [31:0] next_pc,
    output logic [31:0] pc,
    output logic [31:0] imem_addr,
    input  logic [31:0] imem_rdata,
    output logic [31:0] inst
);
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc <= 32'h0000_0000;
        end else if (!halt) begin
            pc <= next_pc;
        end
    end

    assign imem_addr = pc;
    assign inst      = imem_rdata;
endmodule
