module execute #(
    parameter int NUM_THREADS = 4
) (
    input  logic [31:0] pc,
    input  logic [31:0] rs1_data   [NUM_THREADS],
    input  logic [31:0] rs2_data   [NUM_THREADS],
    input  logic [31:0] imm,
    input  logic [3:0]  alu_op,
    input  logic [1:0]  alu_src_a,
    input  logic        alu_src_b,
    input  logic        branch,
    input  logic        jal,
    input  logic        jalr,
    input  logic [2:0]  funct3,
    output logic [31:0] alu_result [NUM_THREADS],
    output logic [31:0] pc_plus_4,
    output logic [31:0] next_pc    [NUM_THREADS]
);
    assign pc_plus_4 = pc + 32'd4;

    for (genvar t = 0; t < NUM_THREADS; t++) begin : gen_lane
        logic [31:0] op_a, op_b;
        logic [4:0]  shamt;
        logic signed [32:0] mul_a, mul_b;
        logic [63:0]        mul_prod;
        logic               branch_taken;
        logic [31:0]        target_pc;

        always_comb begin
            unique case (alu_src_a)
                2'd0:    op_a = rs1_data[t];
                2'd1:    op_a = pc;
                2'd2:    op_a = 32'd0;
                default: op_a = 32'd0;
            endcase
        end

        assign op_b  = alu_src_b ? imm : rs2_data[t];
        assign shamt = op_b[4:0];

        // Unified 33-bit signed multiplier for MUL/MULH/MULHSU/MULHU
        assign mul_a = (alu_op == 4'd13) ? $signed({1'b0, op_a}) : $signed({op_a[31], op_a});
        assign mul_b = (alu_op == 4'd12 || alu_op == 4'd13) ? $signed({1'b0, op_b}) : $signed({op_b[31], op_b});
        assign mul_prod = 64'(mul_a * mul_b);

        always_comb begin
            unique case (alu_op)
                4'd0:    alu_result[t] = op_a + op_b;
                4'd1:    alu_result[t] = op_a - op_b;
                4'd2:    alu_result[t] = op_a << shamt;
                4'd3:    alu_result[t] = ($signed(op_a) < $signed(op_b)) ? 32'd1 : 32'd0;
                4'd4:    alu_result[t] = (op_a < op_b) ? 32'd1 : 32'd0;
                4'd5:    alu_result[t] = op_a ^ op_b;
                4'd6:    alu_result[t] = op_a >> shamt;
                4'd7:    alu_result[t] = $unsigned($signed(op_a) >>> shamt);
                4'd8:    alu_result[t] = op_a | op_b;
                4'd9:    alu_result[t] = op_a & op_b;
                4'd10:   alu_result[t] = mul_prod[31:0];  // MUL
                4'd11,
                4'd12,
                4'd13:   alu_result[t] = mul_prod[63:32]; // MULH / MULHSU / MULHU
                default: alu_result[t] = 32'd0;
            endcase
        end

        always_comb begin
            branch_taken = 1'b0;
            if (branch) begin
                unique case (funct3)
                    3'h0: branch_taken = (rs1_data[t] == rs2_data[t]);
                    3'h1: branch_taken = (rs1_data[t] != rs2_data[t]);
                    3'h4: branch_taken = ($signed(rs1_data[t]) < $signed(rs2_data[t]));
                    3'h5: branch_taken = ($signed(rs1_data[t]) >= $signed(rs2_data[t]));
                    3'h6: branch_taken = (rs1_data[t] < rs2_data[t]);
                    3'h7: branch_taken = (rs1_data[t] >= rs2_data[t]);
                    default: branch_taken = 1'b0;
                endcase
            end
        end

        always_comb begin
            if (jalr) begin
                target_pc = (rs1_data[t] + imm) & ~32'd1;
            end else begin
                target_pc = pc + imm;
            end
        end

        assign next_pc[t] = (jal || jalr || branch_taken) ? target_pc : pc_plus_4;
    end
endmodule
