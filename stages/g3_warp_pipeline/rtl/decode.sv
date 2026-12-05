module decode (
    input  logic [31:0] inst,
    output logic [4:0]  rs1,
    output logic [4:0]  rs2,
    output logic [4:0]  rd,
    output logic [2:0]  funct3,
    output logic [31:0] imm,
    output logic [3:0]  alu_op,
    output logic [1:0]  alu_src_a, // 0: rs1, 1: pc, 2: zero
    output logic        alu_src_b, // 0: rs2, 1: imm
    output logic        uses_rs1,
    output logic        uses_rs2,
    output logic        branch,
    output logic        jal,
    output logic        jalr,
    output logic        is_call,
    output logic        is_ret,
    output logic        is_load,
    output logic        is_store,
    output logic        is_ctrl,
    output logic        rd_we,
    output logic [1:0]  wb_sel,    // 0: alu, 1: mem, 2: pc+4, 3: csr
    output logic [11:0] csr_addr,
    output logic        is_exit
);
    logic [6:0] opcode;
    logic [6:0] funct7;

    assign opcode   = inst[6:0];
    assign rd       = inst[11:7];
    assign funct3   = inst[14:12];
    assign rs1      = inst[19:15];
    assign rs2      = inst[24:20];
    assign funct7   = inst[31:25];
    assign csr_addr = inst[31:20];

    logic [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;
    assign imm_i = {{20{inst[31]}}, inst[31:20]};
    assign imm_s = {{20{inst[31]}}, inst[31:25], inst[11:7]};
    assign imm_b = {{19{inst[31]}}, inst[31], inst[7], inst[30:25], inst[11:8], 1'b0};
    assign imm_u = {inst[31:12], 12'b0};
    assign imm_j = {{11{inst[31]}}, inst[31], inst[19:12], inst[20], inst[30:21], 1'b0};

    // Track x1 (ra) only (-mno-relax expands `call` to auipc ra + jalr ra, off(ra))
    assign is_call = (jal && (rd == 5'd1)) || (jalr && (rd == 5'd1));
    assign is_ret  = (jalr && (rd != 5'd1) && (rs1 == 5'd1));
    assign is_ctrl = branch || jal || jalr || is_exit;

    always_comb begin
        imm       = 32'd0;
        alu_op    = 4'd0;
        alu_src_a = 2'd0;
        alu_src_b = 1'b0;
        uses_rs1  = 1'b0;
        uses_rs2  = 1'b0;
        branch    = 1'b0;
        jal       = 1'b0;
        jalr      = 1'b0;
        is_load   = 1'b0;
        is_store  = 1'b0;
        rd_we     = 1'b0;
        wb_sel    = 2'd0;
        is_exit   = 1'b0;

        unique case (opcode)
            7'h37: begin // LUI
                imm       = imm_u;
                alu_src_a = 2'd2;
                alu_src_b = 1'b1;
                alu_op    = 4'd0;
                rd_we     = 1'b1;
                wb_sel    = 2'd0;
            end
            7'h17: begin // AUIPC
                imm       = imm_u;
                alu_src_a = 2'd1;
                alu_src_b = 1'b1;
                alu_op    = 4'd0;
                rd_we     = 1'b1;
                wb_sel    = 2'd0;
            end
            7'h6F: begin // JAL
                imm    = imm_j;
                jal    = 1'b1;
                rd_we  = 1'b1;
                wb_sel = 2'd2;
            end
            7'h67: begin // JALR
                imm      = imm_i;
                jalr     = 1'b1;
                uses_rs1 = 1'b1;
                rd_we    = 1'b1;
                wb_sel   = 2'd2;
            end
            7'h63: begin // BRANCH
                imm      = imm_b;
                branch   = 1'b1;
                uses_rs1 = 1'b1;
                uses_rs2 = 1'b1;
            end
            7'h03: begin // LOAD
                imm       = imm_i;
                alu_src_a = 2'd0;
                alu_src_b = 1'b1;
                alu_op    = 4'd0;
                uses_rs1  = 1'b1;
                is_load   = 1'b1;
                rd_we     = 1'b1;
                wb_sel    = 2'd1;
            end
            7'h23: begin // STORE
                imm       = imm_s;
                alu_src_a = 2'd0;
                alu_src_b = 1'b1;
                alu_op    = 4'd0;
                uses_rs1  = 1'b1;
                uses_rs2  = 1'b1;
                is_store  = 1'b1;
            end
            7'h13: begin // OP-IMM
                imm       = imm_i;
                alu_src_a = 2'd0;
                alu_src_b = 1'b1;
                uses_rs1  = 1'b1;
                rd_we     = 1'b1;
                wb_sel    = 2'd0;
                unique case (funct3)
                    3'h0: alu_op = 4'd0; // ADDI
                    3'h1: alu_op = 4'd2; // SLLI
                    3'h2: alu_op = 4'd3; // SLTI
                    3'h3: alu_op = 4'd4; // SLTIU
                    3'h4: alu_op = 4'd5; // XORI
                    3'h5: alu_op = funct7[5] ? 4'd7 : 4'd6; // SRAI / SRLI
                    3'h6: alu_op = 4'd8; // ORI
                    3'h7: alu_op = 4'd9; // ANDI
                    default: alu_op = 4'd0;
                endcase
            end
            7'h33: begin // OP (+ Zmmul)
                alu_src_a = 2'd0;
                alu_src_b = 1'b0;
                uses_rs1  = 1'b1;
                uses_rs2  = 1'b1;
                rd_we     = 1'b1;
                wb_sel    = 2'd0;
                if (funct7 == 7'h01) begin
                    unique case (funct3)
                        3'h0: alu_op = 4'd10; // MUL
                        3'h1: alu_op = 4'd11; // MULH
                        3'h2: alu_op = 4'd12; // MULHSU
                        3'h3: alu_op = 4'd13; // MULHU
                        default: alu_op = 4'd0;
                    endcase
                end else begin
                    unique case (funct3)
                        3'h0: alu_op = funct7[5] ? 4'd1 : 4'd0; // SUB / ADD
                        3'h1: alu_op = 4'd2; // SLL
                        3'h2: alu_op = 4'd3; // SLT
                        3'h3: alu_op = 4'd4; // SLTU
                        3'h4: alu_op = 4'd5; // XOR
                        3'h5: alu_op = funct7[5] ? 4'd7 : 4'd6; // SRA / SRL
                        3'h6: alu_op = 4'd8; // OR
                        3'h7: alu_op = 4'd9; // AND
                        default: alu_op = 4'd0;
                    endcase
                end
            end
            7'h73: begin // SYSTEM (CSRRS read-only)
                if (funct3 == 3'h2) begin
                    rd_we  = 1'b1;
                    wb_sel = 2'd3;
                end
            end
            7'h0B: begin // custom-0: GPU_EXIT
                if (funct3 == 3'h0) begin
                    is_exit = 1'b1;
                end
            end
            default: begin
            end
        endcase
    end
endmodule
