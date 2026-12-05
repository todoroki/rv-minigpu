module scoreboard (
    input  logic       clk,
    input  logic       rst_n,
    // Issue query
    input  logic [4:0] rs1,
    input  logic [4:0] rs2,
    input  logic [4:0] rd,
    input  logic       uses_rs1,
    input  logic       uses_rs2,
    input  logic       rd_we,
    // Issue reserve
    input  logic       issue_fire,
    input  logic       issue_is_load,
    // WB release (takes effect on next clock edge; no forwarding)
    input  logic       wb_valid,
    input  logic [4:0] wb_rd,
    // Hazard outputs
    output logic       raw_mem_hazard,
    output logic       raw_alu_hazard,
    output logic       waw_hazard
);
    logic [31:0] reg_busy;
    logic [31:0] reg_busy_is_mem;

    logic rs1_busy, rs2_busy;
    assign rs1_busy = uses_rs1 && (rs1 != 5'd0) && reg_busy[rs1];
    assign rs2_busy = uses_rs2 && (rs2 != 5'd0) && reg_busy[rs2];

    assign raw_mem_hazard = (rs1_busy && reg_busy_is_mem[rs1]) ||
                            (rs2_busy && reg_busy_is_mem[rs2]);
    assign raw_alu_hazard = !raw_mem_hazard && (rs1_busy || rs2_busy);
    assign waw_hazard     = rd_we && (rd != 5'd0) && reg_busy[rd];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            reg_busy        <= 32'd0;
            reg_busy_is_mem <= 32'd0;
        end else begin
            if (wb_valid && (wb_rd != 5'd0)) begin
                reg_busy[wb_rd]        <= 1'b0;
                reg_busy_is_mem[wb_rd] <= 1'b0;
            end
            if (issue_fire && rd_we && (rd != 5'd0)) begin
                reg_busy[rd]        <= 1'b1;
                reg_busy_is_mem[rd] <= issue_is_load;
            end
        end
    end
endmodule
