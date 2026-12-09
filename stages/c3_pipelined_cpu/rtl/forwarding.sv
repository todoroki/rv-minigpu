module forwarding (
    input  logic [4:0] id_ex_rs1,
    input  logic [4:0] id_ex_rs2,
    input  logic       id_ex_uses_rs1,
    input  logic       id_ex_uses_rs2,
    input  logic       ex_mem_valid,
    input  logic       ex_mem_rd_we,
    input  logic       ex_mem_is_load,
    input  logic [4:0] ex_mem_rd,
    input  logic       mem_wb_valid,
    input  logic       mem_wb_rd_we,
    input  logic [4:0] mem_wb_rd,
    output logic [1:0] fwd_a_sel, // 0: ID/EX, 1: EX/MEM, 2: MEM/WB
    output logic [1:0] fwd_b_sel  // 0: ID/EX, 1: EX/MEM, 2: MEM/WB
);
    logic ex_mem_can_fwd;
    logic mem_wb_can_fwd;

    assign ex_mem_can_fwd = ex_mem_valid && ex_mem_rd_we && (ex_mem_rd != 5'd0) && !ex_mem_is_load;
    assign mem_wb_can_fwd = mem_wb_valid && mem_wb_rd_we && (mem_wb_rd != 5'd0);

    always_comb begin
        fwd_a_sel = 2'd0;
        if (id_ex_uses_rs1 && (id_ex_rs1 != 5'd0)) begin
            if (ex_mem_can_fwd && (ex_mem_rd == id_ex_rs1)) begin
                fwd_a_sel = 2'd1;
            end else if (mem_wb_can_fwd && (mem_wb_rd == id_ex_rs1)) begin
                fwd_a_sel = 2'd2;
            end
        end

        fwd_b_sel = 2'd0;
        if (id_ex_uses_rs2 && (id_ex_rs2 != 5'd0)) begin
            if (ex_mem_can_fwd && (ex_mem_rd == id_ex_rs2)) begin
                fwd_b_sel = 2'd1;
            end else if (mem_wb_can_fwd && (mem_wb_rd == id_ex_rs2)) begin
                fwd_b_sel = 2'd2;
            end
        end
    end
endmodule
