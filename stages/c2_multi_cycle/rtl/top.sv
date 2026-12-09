module top (
    input  logic        clk,
    input  logic        rst_n,
    // IMEM valid/ready interface
    output logic        imem_req_valid,
    input  logic        imem_req_ready,
    output logic [31:0] imem_req_addr,
    input  logic        imem_resp_valid,
    output logic        imem_resp_ready,
    input  logic [31:0] imem_resp_rdata,
    // DMEM valid/ready interface
    output logic        dmem_req_valid,
    input  logic        dmem_req_ready,
    output logic        dmem_req_we,
    output logic [31:0] dmem_req_addr,
    output logic [31:0] dmem_req_wdata,
    output logic [3:0]  dmem_req_wstrb,
    input  logic        dmem_resp_valid,
    output logic        dmem_resp_ready,
    input  logic [31:0] dmem_resp_rdata,
    // Commit & status outputs
    output logic        commit_valid,
    output logic [31:0] commit_pc,
    output logic [31:0] commit_inst,
    output logic [4:0]  commit_rd,
    output logic [31:0] commit_wdata,
    output logic [3:0]  commit_mem_wstrb,
    output logic [31:0] commit_mem_addr,
    output logic [31:0] commit_mem_wdata,
    output logic        halted,
    output logic [2:0]  fsm_state
);
    logic [31:0] ir;
    logic [4:0]  rs1, rs2, rd;
    logic [2:0]  funct3;
    logic [31:0] imm;
    logic [3:0]  alu_op;
    logic [1:0]  alu_src_a, wb_sel, mem_size;
    logic        alu_src_b, uses_rs1, uses_rs2;
    logic        is_branch, is_jal, is_jalr, is_load, is_store, is_exit;
    logic        rd_we, mem_unsigned;

    logic [31:0] rf_rs1_data, rf_rs2_data;
    logic        rf_we;
    logic [4:0]  rf_rd;
    logic [31:0] rf_wdata;

    logic [31:0] ex_pc, ex_reg_a, ex_reg_b, ex_alu_result, ex_pc_plus_4, ex_next_pc;
    logic        ex_branch_taken;
    wire _unused_ex = &{1'b0, ex_pc_plus_4, ex_branch_taken};

    logic [31:0] lsu_addr, lsu_wdata_in, lsu_dmem_addr, lsu_dmem_wdata, lsu_load_data;
    logic [3:0]  lsu_dmem_wstrb;

    decode u_decode (
        .inst         (ir),
        .rs1          (rs1),
        .rs2          (rs2),
        .rd           (rd),
        .funct3       (funct3),
        .imm          (imm),
        .alu_op       (alu_op),
        .alu_src_a    (alu_src_a),
        .alu_src_b    (alu_src_b),
        .uses_rs1     (uses_rs1),
        .uses_rs2     (uses_rs2),
        .is_branch    (is_branch),
        .is_jal       (is_jal),
        .is_jalr      (is_jalr),
        .is_load      (is_load),
        .is_store     (is_store),
        .is_exit      (is_exit),
        .rd_we        (rd_we),
        .wb_sel       (wb_sel),
        .mem_size     (mem_size),
        .mem_unsigned (mem_unsigned)
    );

    regfile u_regfile (
        .clk      (clk),
        .rst_n    (rst_n),
        .rs1      (rs1),
        .rs2      (rs2),
        .rs1_data (rf_rs1_data),
        .rs2_data (rf_rs2_data),
        .we       (rf_we),
        .rd       (rf_rd),
        .wdata    (rf_wdata)
    );

    execute u_execute (
        .pc           (ex_pc),
        .rs1_data     (ex_reg_a),
        .rs2_data     (ex_reg_b),
        .imm          (imm),
        .alu_op       (alu_op),
        .alu_src_a    (alu_src_a),
        .alu_src_b    (alu_src_b),
        .is_branch    (is_branch),
        .is_jal       (is_jal),
        .is_jalr      (is_jalr),
        .funct3       (funct3),
        .alu_result   (ex_alu_result),
        .pc_plus_4    (ex_pc_plus_4),
        .branch_taken (ex_branch_taken),
        .next_pc      (ex_next_pc)
    );

    lsu u_lsu (
        .addr         (lsu_addr),
        .wdata_in     (lsu_wdata_in),
        .is_load      (is_load),
        .is_store     (is_store),
        .mem_size     (mem_size),
        .mem_unsigned (mem_unsigned),
        .dmem_addr    (lsu_dmem_addr),
        .dmem_wstrb   (lsu_dmem_wstrb),
        .dmem_wdata   (lsu_dmem_wdata),
        .dmem_rdata   (dmem_resp_rdata),
        .load_data    (lsu_load_data)
    );

    control_fsm u_fsm (
        .clk              (clk),
        .rst_n            (rst_n),
        .imem_req_valid   (imem_req_valid),
        .imem_req_ready   (imem_req_ready),
        .imem_req_addr    (imem_req_addr),
        .imem_resp_valid  (imem_resp_valid),
        .imem_resp_ready  (imem_resp_ready),
        .imem_resp_rdata  (imem_resp_rdata),
        .dmem_req_valid   (dmem_req_valid),
        .dmem_req_ready   (dmem_req_ready),
        .dmem_req_we      (dmem_req_we),
        .dmem_req_addr    (dmem_req_addr),
        .dmem_req_wdata   (dmem_req_wdata),
        .dmem_req_wstrb   (dmem_req_wstrb),
        .dmem_resp_valid  (dmem_resp_valid),
        .dmem_resp_ready  (dmem_resp_ready),
        .ir               (ir),
        .dec_rs1          (rs1),
        .dec_rs2          (rs2),
        .dec_rd           (rd),
        .dec_is_branch    (is_branch),
        .dec_is_load      (is_load),
        .dec_is_store     (is_store),
        .dec_is_exit      (is_exit),
        .dec_rd_we        (rd_we),
        .dec_wb_sel       (wb_sel),
        .dec_uses_rs1     (uses_rs1),
        .dec_uses_rs2     (uses_rs2),
        .rf_rs1_data      (rf_rs1_data),
        .rf_rs2_data      (rf_rs2_data),
        .ex_pc            (ex_pc),
        .ex_reg_a         (ex_reg_a),
        .ex_reg_b         (ex_reg_b),
        .ex_alu_result    (ex_alu_result),
        .ex_next_pc       (ex_next_pc),
        .lsu_addr         (lsu_addr),
        .lsu_wdata_in     (lsu_wdata_in),
        .lsu_dmem_addr    (lsu_dmem_addr),
        .lsu_dmem_wstrb   (lsu_dmem_wstrb),
        .lsu_dmem_wdata   (lsu_dmem_wdata),
        .lsu_load_data    (lsu_load_data),
        .rf_we            (rf_we),
        .rf_rd            (rf_rd),
        .rf_wdata         (rf_wdata),
        .commit_valid     (commit_valid),
        .commit_pc        (commit_pc),
        .commit_inst      (commit_inst),
        .commit_rd        (commit_rd),
        .commit_wdata     (commit_wdata),
        .commit_mem_wstrb (commit_mem_wstrb),
        .commit_mem_addr  (commit_mem_addr),
        .commit_mem_wdata (commit_mem_wdata),
        .halted           (halted),
        .fsm_state        (fsm_state)
    );
endmodule
