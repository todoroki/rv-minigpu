module execute #(
    parameter int NUM_THREADS = 4,
    parameter int NUM_WARPS   = 1
) (
    input  logic                   clk,
    input  logic                   rst_n,
    // Issue -> EX handshake
    input  logic                   issue_ex_fire,
    input  logic [31:0]            in_pc,
    input  logic [31:0]            in_inst,
    input  logic [NUM_THREADS-1:0] in_active_mask,
    input  logic [31:0]            in_rs1_data [NUM_THREADS],
    input  logic [31:0]            in_rs2_data [NUM_THREADS],
    input  logic [31:0]            in_imm,
    input  logic [3:0]             in_alu_op,
    input  logic [1:0]             in_alu_src_a,
    input  logic                   in_alu_src_b,
    input  logic                   in_branch,
    input  logic                   in_jal,
    input  logic                   in_jalr,
    input  logic                   in_is_call,
    input  logic                   in_is_ret,
    input  logic                   in_is_exit,
    input  logic                   in_is_ctrl,
    input  logic [4:0]             in_rd,
    input  logic                   in_rd_we,
    input  logic [1:0]             in_wb_sel,
    input  logic [11:0]            in_csr_addr,
    input  logic [2:0]             in_funct3,
    input  logic [31:0]            in_issue_seq,
    // WB stall from LSU Load response
    input  logic                   lsu_wb_req,
    // Status & control resolution outputs
    output logic                   ex_valid,
    output logic                   ex_fire,
    output logic                   ex_is_ctrl,
    output logic                   ex_is_exit,
    output logic                   ex_is_call,
    output logic                   ex_is_ret,
    output logic [NUM_THREADS-1:0] ex_active_mask,
    output logic [31:0]            ex_next_pc  [NUM_THREADS],
    // WB / Commit outputs
    output logic [4:0]             ex_rd,
    output logic                   ex_rd_we,
    output logic [31:0]            ex_wb_data  [NUM_THREADS],
    output logic [NUM_THREADS-1:0] ex_commit_valid,
    output logic [31:0]            ex_commit_pc,
    output logic [31:0]            ex_commit_inst,
    output logic [31:0]            ex_commit_seq
);
    logic [31:0]            r_pc, r_inst, r_imm, r_seq;
    logic [NUM_THREADS-1:0] r_active_mask;
    logic [31:0]            r_rs1_data [NUM_THREADS];
    logic [31:0]            r_rs2_data [NUM_THREADS];
    logic [3:0]             r_alu_op;
    logic [1:0]             r_alu_src_a, r_wb_sel;
    logic                   r_alu_src_b, r_branch, r_jal, r_jalr;
    logic                   r_is_call, r_is_ret, r_is_exit, r_is_ctrl;
    logic [4:0]             r_rd;
    logic                   r_rd_we;
    logic [11:0]            r_csr_addr;
    logic [2:0]             r_funct3;

    logic ex_needs_wb, ex_wb_stall;
    assign ex_needs_wb = ex_valid && r_rd_we && (r_rd != 5'd0);
    assign ex_wb_stall = ex_needs_wb && lsu_wb_req;
    assign ex_fire     = ex_valid && !ex_wb_stall;

    assign ex_is_ctrl     = r_is_ctrl;
    assign ex_is_exit     = r_is_exit;
    assign ex_is_call     = r_is_call;
    assign ex_is_ret      = r_is_ret;
    assign ex_active_mask = r_active_mask;
    assign ex_rd          = r_rd;
    assign ex_rd_we       = r_rd_we;
    assign ex_commit_valid = ex_fire ? r_active_mask : '0;
    assign ex_commit_pc   = r_pc;
    assign ex_commit_inst = r_inst;
    assign ex_commit_seq  = r_seq;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ex_valid      <= 1'b0;
            r_pc          <= 32'd0;
            r_inst        <= 32'd0;
            r_imm         <= 32'd0;
            r_seq         <= 32'd0;
            r_active_mask <= '0;
            r_alu_op      <= 4'd0;
            r_alu_src_a   <= 2'd0;
            r_wb_sel      <= 2'd0;
            r_alu_src_b   <= 1'b0;
            r_branch      <= 1'b0;
            r_jal         <= 1'b0;
            r_jalr        <= 1'b0;
            r_is_call     <= 1'b0;
            r_is_ret      <= 1'b0;
            r_is_exit     <= 1'b0;
            r_is_ctrl     <= 1'b0;
            r_rd          <= 5'd0;
            r_rd_we       <= 1'b0;
            r_csr_addr    <= 12'd0;
            r_funct3      <= 3'd0;
            for (int t = 0; t < NUM_THREADS; t++) begin
                r_rs1_data[t] <= 32'd0;
                r_rs2_data[t] <= 32'd0;
            end
        end else if (!ex_valid || ex_fire) begin
            ex_valid <= issue_ex_fire;
            if (issue_ex_fire) begin
                r_pc          <= in_pc;
                r_inst        <= in_inst;
                r_imm         <= in_imm;
                r_seq         <= in_issue_seq;
                r_active_mask <= in_active_mask;
                r_alu_op      <= in_alu_op;
                r_alu_src_a   <= in_alu_src_a;
                r_wb_sel      <= in_wb_sel;
                r_alu_src_b   <= in_alu_src_b;
                r_branch      <= in_branch;
                r_jal         <= in_jal;
                r_jalr        <= in_jalr;
                r_is_call     <= in_is_call;
                r_is_ret      <= in_is_ret;
                r_is_exit     <= in_is_exit;
                r_is_ctrl     <= in_is_ctrl;
                r_rd          <= in_rd;
                r_rd_we       <= in_rd_we;
                r_csr_addr    <= in_csr_addr;
                r_funct3      <= in_funct3;
                for (int t = 0; t < NUM_THREADS; t++) begin
                    r_rs1_data[t] <= in_rs1_data[t];
                    r_rs2_data[t] <= in_rs2_data[t];
                end
            end
        end
    end

    logic [31:0] pc_plus_4;
    assign pc_plus_4 = r_pc + 32'd4;

    for (genvar t = 0; t < NUM_THREADS; t++) begin : gen_lane
        logic [31:0]        op_a, op_b;
        logic [4:0]         shamt;
        logic signed [32:0] mul_a, mul_b;
        logic [63:0]        mul_prod;
        logic [31:0]        alu_result;
        logic [31:0]        csr_rdata;
        logic               branch_taken;
        logic [31:0]        target_pc;

        always_comb begin
            unique case (r_alu_src_a)
                2'd0:    op_a = r_rs1_data[t];
                2'd1:    op_a = r_pc;
                2'd2:    op_a = 32'd0;
                default: op_a = 32'd0;
            endcase
        end

        assign op_b  = r_alu_src_b ? r_imm : r_rs2_data[t];
        assign shamt = op_b[4:0];

        assign mul_a = (r_alu_op == 4'd13) ? $signed({1'b0, op_a}) : $signed({op_a[31], op_a});
        assign mul_b = (r_alu_op == 4'd12 || r_alu_op == 4'd13) ? $signed({1'b0, op_b}) : $signed({op_b[31], op_b});
        assign mul_prod = 64'(mul_a * mul_b);

        always_comb begin
            unique case (r_alu_op)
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
                4'd10:   alu_result = mul_prod[31:0];
                4'd11,
                4'd12,
                4'd13:   alu_result = mul_prod[63:32];
                default: alu_result = 32'd0;
            endcase
        end

        always_comb begin
            unique case (r_csr_addr)
                12'hCC0: csr_rdata = 32'(t);
                12'hCC1: csr_rdata = 32'd0;
                12'hCC2: csr_rdata = 32'(NUM_THREADS);
                12'hCC3: csr_rdata = 32'(NUM_WARPS);
                default: csr_rdata = 32'd0;
            endcase
        end

        always_comb begin
            unique case (r_wb_sel)
                2'd0:    ex_wb_data[t] = alu_result;
                2'd2:    ex_wb_data[t] = pc_plus_4;
                2'd3:    ex_wb_data[t] = csr_rdata;
                default: ex_wb_data[t] = 32'd0;
            endcase
        end

        always_comb begin
            branch_taken = 1'b0;
            if (r_branch) begin
                unique case (r_funct3)
                    3'h0: branch_taken = (r_rs1_data[t] == r_rs2_data[t]);
                    3'h1: branch_taken = (r_rs1_data[t] != r_rs2_data[t]);
                    3'h4: branch_taken = ($signed(r_rs1_data[t]) < $signed(r_rs2_data[t]));
                    3'h5: branch_taken = ($signed(r_rs1_data[t]) >= $signed(r_rs2_data[t]));
                    3'h6: branch_taken = (r_rs1_data[t] < r_rs2_data[t]);
                    3'h7: branch_taken = (r_rs1_data[t] >= r_rs2_data[t]);
                    default: branch_taken = 1'b0;
                endcase
            end
        end

        always_comb begin
            if (r_jalr) begin
                target_pc = (r_rs1_data[t] + r_imm) & ~32'd1;
            end else begin
                target_pc = r_pc + r_imm;
            end
        end

        assign ex_next_pc[t] = (r_jal || r_jalr || branch_taken) ? target_pc : pc_plus_4;
    end
endmodule
