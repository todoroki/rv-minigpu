module top #(
    parameter int NUM_THREADS = 4
) (
    input  logic        clk,
    input  logic        rst_n,
    output logic [31:0] imem_addr,
    input  logic [31:0] imem_rdata,
    output logic [31:0] dmem_addr    [NUM_THREADS],
    output logic [3:0]  dmem_wstrb   [NUM_THREADS],
    output logic [31:0] dmem_wdata   [NUM_THREADS],
    input  logic [31:0] dmem_rdata   [NUM_THREADS],
    output logic        commit_valid,
    output logic [31:0] commit_pc,
    output logic [31:0] commit_inst,
    output logic [4:0]  commit_rd    [NUM_THREADS],
    output logic [31:0] commit_wdata [NUM_THREADS],
    output logic        diverge_error,
    output logic        halted
);
    logic [31:0] pc, next_pc, inst, pc_plus_4;
    logic [4:0]  rs1, rs2, rd;
    logic [2:0]  funct3;
    logic [31:0] imm;
    logic [3:0]  alu_op;
    logic [1:0]  alu_src_a, wb_sel;
    logic        alu_src_b, branch, jal, jalr, mem_read, mem_write, rd_we, is_exit;
    logic [11:0] csr_addr;
    logic [31:0] rs1_data   [NUM_THREADS];
    logic [31:0] rs2_data   [NUM_THREADS];
    logic [31:0] alu_result [NUM_THREADS];
    logic [31:0] load_data  [NUM_THREADS];

    assign halted       = is_exit;
    assign commit_valid = rst_n;
    assign commit_pc    = pc;
    assign commit_inst  = inst;

    fetch u_fetch (
        .clk        (clk),
        .rst_n      (rst_n),
        .halt       (is_exit),
        .next_pc    (next_pc),
        .pc         (pc),
        .imem_addr  (imem_addr),
        .imem_rdata (imem_rdata),
        .inst       (inst)
    );

    decode u_decode (
        .inst      (inst),
        .rs1       (rs1),
        .rs2       (rs2),
        .rd        (rd),
        .funct3    (funct3),
        .imm       (imm),
        .alu_op    (alu_op),
        .alu_src_a (alu_src_a),
        .alu_src_b (alu_src_b),
        .branch    (branch),
        .jal       (jal),
        .jalr      (jalr),
        .mem_read  (mem_read),
        .mem_write (mem_write),
        .rd_we     (rd_we),
        .wb_sel    (wb_sel),
        .csr_addr  (csr_addr),
        .is_exit   (is_exit)
    );

    execute #(
        .NUM_THREADS (NUM_THREADS)
    ) u_execute (
        .pc            (pc),
        .rs1_data      (rs1_data),
        .rs2_data      (rs2_data),
        .imm           (imm),
        .alu_op        (alu_op),
        .alu_src_a     (alu_src_a),
        .alu_src_b     (alu_src_b),
        .branch        (branch),
        .jal           (jal),
        .jalr          (jalr),
        .funct3        (funct3),
        .alu_result    (alu_result),
        .pc_plus_4     (pc_plus_4),
        .next_pc       (next_pc),
        .diverge_error (diverge_error)
    );

    lsu #(
        .NUM_THREADS (NUM_THREADS)
    ) u_lsu (
        .addr       (alu_result),
        .rs2_data   (rs2_data),
        .mem_read   (mem_read),
        .mem_write  (mem_write),
        .funct3     (funct3),
        .dmem_addr  (dmem_addr),
        .dmem_wstrb (dmem_wstrb),
        .dmem_wdata (dmem_wdata),
        .dmem_rdata (dmem_rdata),
        .load_data  (load_data)
    );

    writeback #(
        .NUM_THREADS (NUM_THREADS),
        .NUM_WARPS   (1)
    ) u_writeback (
        .clk          (clk),
        .rst_n        (rst_n),
        .halt         (is_exit),
        .rs1          (rs1),
        .rs2          (rs2),
        .rd           (rd),
        .rd_we        (rd_we),
        .wb_sel       (wb_sel),
        .csr_addr     (csr_addr),
        .alu_result   (alu_result),
        .load_data    (load_data),
        .pc_plus_4    (pc_plus_4),
        .rs1_data     (rs1_data),
        .rs2_data     (rs2_data),
        .commit_rd    (commit_rd),
        .commit_wdata (commit_wdata)
    );
endmodule
