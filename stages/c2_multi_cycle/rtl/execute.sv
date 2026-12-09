module execute (
    input  logic [31:0] pc,
    input  logic [31:0] rs1_data,
    input  logic [31:0] rs2_data,
    input  logic [31:0] imm,
    input  logic [3:0]  alu_op,
    input  logic [1:0]  alu_src_a,
    input  logic        alu_src_b,
    input  logic        is_branch,
    input  logic        is_jal,
    input  logic        is_jalr,
    input  logic [2:0]  funct3,
    output logic [31:0] alu_result,
    output logic [31:0] pc_plus_4,
    output logic        branch_taken,
    output logic [31:0] next_pc
);
    logic [31:0] op_a, op_b;
    logic [4:0]  shamt;
    logic [31:0] target_pc;

    assign pc_plus_4 = pc + 32'd4;

    always_comb begin
        unique case (alu_src_a)
            2'd0:    op_a = rs1_data;
            2'd1:    op_a = pc;
            2'd2:    op_a = 32'd0;
            default: op_a = 32'd0;
        endcase
    end

    assign op_b  = alu_src_b ? imm : rs2_data;
    assign shamt = op_b[4:0];

    always_comb begin
        unique case (alu_op)
            4'd0:    alu_result = op_a + op_b;
            4'd1:    alu_result = op_a - op_b;
            4'd2:    alu_result = op_a << shamt;
            4'd3:    alu_result = ($signed(op_a) < $signed(op_b)) ? 32'd1 : 32'd0;
            4'd4:    alu_result = (op_a < op_b) ? 32'd1 : 32'd0;
            4'd5:    alu_result = op_a ^ op_b;
            4'd6:    alu_result = op_a >> shamt;
            4'd7:    alu_result = $unsigned($signed(op_a) >>> shamt);
            4'd8:    alu_result = op_a | op_b;
            4'd9:    alu_result = op_a & op_b;
            default: alu_result = 32'd0;
        endcase
    end

    always_comb begin
        branch_taken = 1'b0;
        if (is_branch) begin
            unique case (funct3)
                3'h0: branch_taken = (rs1_data == rs2_data);
                3'h1: branch_taken = (rs1_data != rs2_data);
                3'h4: branch_taken = ($signed(rs1_data) < $signed(rs2_data));
                3'h5: branch_taken = ($signed(rs1_data) >= $signed(rs2_data));
                3'h6: branch_taken = (rs1_data < rs2_data);
                3'h7: branch_taken = (rs1_data >= rs2_data);
                default: branch_taken = 1'b0;
            endcase
        end
    end

    always_comb begin
        if (is_jalr) begin
            target_pc = (rs1_data + imm) & ~32'd1;
        end else begin
            target_pc = pc + imm;
        end
    end

    assign next_pc = (is_jal || is_jalr || branch_taken) ? target_pc : pc_plus_4;
endmodule
