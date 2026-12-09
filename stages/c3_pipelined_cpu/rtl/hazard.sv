module hazard (
    input  logic       id_ex_valid,
    input  logic       id_ex_is_load,
    input  logic [4:0] id_ex_rd,
    input  logic       id_uses_rs1,
    input  logic       id_uses_rs2,
    input  logic [4:0] id_rs1,
    input  logic [4:0] id_rs2,
    input  logic       ex_branch_taken,
    input  logic       id_ex_is_jal,
    input  logic       id_ex_is_jalr,
    output logic       load_use_stall,
    output logic       ex_redirect
);
    assign load_use_stall = id_ex_valid && id_ex_is_load && (id_ex_rd != 5'd0) &&
                            ((id_uses_rs1 && (id_rs1 == id_ex_rd)) ||
                             (id_uses_rs2 && (id_rs2 == id_ex_rd)));

    assign ex_redirect = id_ex_valid && (ex_branch_taken || id_ex_is_jal || id_ex_is_jalr);
endmodule
