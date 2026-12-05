module top #(
    parameter int NUM_THREADS = 4
) (
    input  logic                   clk,
    input  logic                   rst_n,
    // Instruction memory (combinational)
    output logic [31:0]            imem_addr,
    input  logic [31:0]            imem_rdata,
    // Data memory (valid/ready tagged interface)
    output logic                   mem_req_valid,
    input  logic                   mem_req_ready,
    output logic [3:0]             mem_req_tag,
    output logic                   mem_req_we,
    output logic [NUM_THREADS-1:0] mem_req_mask,
    output logic [31:0]            mem_req_addr  [NUM_THREADS],
    output logic [31:0]            mem_req_wdata [NUM_THREADS],
    output logic [3:0]             mem_req_wstrb [NUM_THREADS],
    input  logic                   mem_resp_valid,
    output logic                   mem_resp_ready,
    input  logic [3:0]             mem_resp_tag,
    input  logic [31:0]            mem_resp_rdata [NUM_THREADS],
    // EX commit port (for verification log)
    output logic [NUM_THREADS-1:0] ex_commit_valid,
    output logic [31:0]            ex_commit_pc,
    output logic [31:0]            ex_commit_inst,
    output logic [31:0]            ex_commit_seq,
    output logic [4:0]             ex_commit_rd    [NUM_THREADS],
    output logic [31:0]            ex_commit_wdata [NUM_THREADS],
    // LSU commit port (for verification log)
    output logic [NUM_THREADS-1:0] lsu_commit_valid,
    output logic [31:0]            lsu_commit_pc,
    output logic [31:0]            lsu_commit_inst,
    output logic [31:0]            lsu_commit_seq,
    output logic [4:0]             lsu_commit_rd    [NUM_THREADS],
    output logic [31:0]            lsu_commit_wdata [NUM_THREADS],
    output logic [3:0]             lsu_commit_wstrb [NUM_THREADS],
    output logic [31:0]            lsu_commit_addr  [NUM_THREADS],
    output logic [31:0]            lsu_commit_wdata_mem [NUM_THREADS],
    // Exclusive warp state (0:ISSUED, 1:STALL_CTRL, 2:STALL_RAW_MEM, 3:STALL_RAW_ALU, 4:STALL_WAW, 5:STALL_LSU)
    output logic [2:0]             warp_state,
    output logic [NUM_THREADS-1:0] issued_mask,
    output logic                   depth_error,
    output logic                   warp_done
);
    // Fetch / Decode / Issue signals
    logic                   pc_pending, any_eligible;
    logic [NUM_THREADS-1:0] active_mask;
    logic [31:0]            pc, inst;
    logic [4:0]             rs1, rs2, rd;
    logic [2:0]             funct3;
    logic [31:0]            imm;
    logic [3:0]             alu_op;
    logic [1:0]             alu_src_a, wb_sel;
    logic                   alu_src_b, uses_rs1, uses_rs2;
    logic                   branch, jal, jalr, is_call, is_ret;
    logic                   is_load, is_store, is_ctrl, rd_we, is_exit;
    logic [11:0]            csr_addr;

    // Scoreboard signals
    logic                   raw_mem_hazard, raw_alu_hazard, waw_hazard;
    logic                   sb_wb_valid;
    logic [4:0]             sb_wb_rd;

    // EX / LSU / WB signals
    logic [31:0]            rs1_data   [NUM_THREADS];
    logic [31:0]            rs2_data   [NUM_THREADS];
    logic                   ex_valid, ex_fire, ex_is_ctrl, ex_is_exit, ex_is_call, ex_is_ret;
    logic [NUM_THREADS-1:0] ex_active_mask;
    logic [31:0]            ex_next_pc [NUM_THREADS];
    logic [4:0]             ex_rd;
    logic                   ex_rd_we;
    logic [31:0]            ex_wb_data [NUM_THREADS];

    logic                   lsu_busy, lsu_wb_req;
    logic [4:0]             lsu_rd;
    logic [31:0]            lsu_load_data [NUM_THREADS];

    // Issue control & sequence counter
    logic        is_lsu_op, ex_struct_stall, lsu_struct_stall, exit_drain_stall;
    logic        issue_fire, issue_ex_fire, issue_lsu_fire;
    logic [31:0] issue_seq;

    assign is_lsu_op        = is_load || is_store;
    assign ex_struct_stall  = !is_lsu_op && ex_valid && !ex_fire;
    assign lsu_struct_stall = is_lsu_op && lsu_busy;
    assign exit_drain_stall = is_exit && (ex_valid || lsu_busy);

    always_comb begin
        issue_fire = 1'b0;
        warp_state = 3'd5;
        if (!rst_n || !any_eligible) begin
            issue_fire = 1'b0;
            warp_state = 3'd1;
        end else if (pc_pending) begin
            warp_state = 3'd1; // STALL_CTRL
        end else if (raw_mem_hazard) begin
            warp_state = 3'd2; // STALL_RAW_MEM
        end else if (raw_alu_hazard) begin
            warp_state = 3'd3; // STALL_RAW_ALU
        end else if (waw_hazard) begin
            warp_state = 3'd4; // STALL_WAW
        end else if (ex_struct_stall || lsu_struct_stall || exit_drain_stall) begin
            warp_state = 3'd5; // STALL_LSU
        end else begin
            issue_fire = 1'b1;
            warp_state = 3'd0; // ISSUED
        end
    end

    assign issue_ex_fire  = issue_fire && !is_lsu_op;
    assign issue_lsu_fire = issue_fire && is_lsu_op;
    assign issued_mask    = issue_fire ? active_mask : '0;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            issue_seq <= 32'd0;
        end else if (issue_fire) begin
            issue_seq <= issue_seq + 32'd1;
        end
    end

    // Export LSU stored bus fields for commit log
    assign lsu_commit_wstrb     = mem_req_wstrb;
    assign lsu_commit_addr      = mem_req_addr;
    assign lsu_commit_wdata_mem = mem_req_wdata;

    fetch #(
        .NUM_THREADS (NUM_THREADS)
    ) u_fetch (
        .clk            (clk),
        .rst_n          (rst_n),
        .issue_fire     (issue_fire),
        .issue_is_ctrl  (is_ctrl),
        .stall_mask     ('0),
        .ex_fire        (ex_fire),
        .ex_is_ctrl     (ex_is_ctrl),
        .ex_is_exit     (ex_is_exit),
        .ex_is_call     (ex_is_call),
        .ex_is_ret      (ex_is_ret),
        .ex_active_mask (ex_active_mask),
        .ex_next_pc     (ex_next_pc),
        .pc_pending     (pc_pending),
        .any_eligible   (any_eligible),
        .active_mask    (active_mask),
        .pc             (pc),
        .imem_addr      (imem_addr),
        .imem_rdata     (imem_rdata),
        .inst           (inst),
        .depth_error    (depth_error),
        .warp_done      (warp_done)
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
        .uses_rs1  (uses_rs1),
        .uses_rs2  (uses_rs2),
        .branch    (branch),
        .jal       (jal),
        .jalr      (jalr),
        .is_call   (is_call),
        .is_ret    (is_ret),
        .is_load   (is_load),
        .is_store  (is_store),
        .is_ctrl   (is_ctrl),
        .rd_we     (rd_we),
        .wb_sel    (wb_sel),
        .csr_addr  (csr_addr),
        .is_exit   (is_exit)
    );

    scoreboard u_scoreboard (
        .clk            (clk),
        .rst_n          (rst_n),
        .rs1            (rs1),
        .rs2            (rs2),
        .rd             (rd),
        .uses_rs1       (uses_rs1),
        .uses_rs2       (uses_rs2),
        .rd_we          (rd_we),
        .issue_fire     (issue_fire),
        .issue_is_load  (is_load),
        .wb_valid       (sb_wb_valid),
        .wb_rd          (sb_wb_rd),
        .raw_mem_hazard (raw_mem_hazard),
        .raw_alu_hazard (raw_alu_hazard),
        .waw_hazard     (waw_hazard)
    );

    execute #(
        .NUM_THREADS (NUM_THREADS),
        .NUM_WARPS   (1)
    ) u_execute (
        .clk             (clk),
        .rst_n           (rst_n),
        .issue_ex_fire   (issue_ex_fire),
        .in_pc           (pc),
        .in_inst         (inst),
        .in_active_mask  (active_mask),
        .in_rs1_data     (rs1_data),
        .in_rs2_data     (rs2_data),
        .in_imm          (imm),
        .in_alu_op       (alu_op),
        .in_alu_src_a    (alu_src_a),
        .in_alu_src_b    (alu_src_b),
        .in_branch       (branch),
        .in_jal          (jal),
        .in_jalr         (jalr),
        .in_is_call      (is_call),
        .in_is_ret       (is_ret),
        .in_is_exit      (is_exit),
        .in_is_ctrl      (is_ctrl),
        .in_rd           (rd),
        .in_rd_we        (rd_we),
        .in_wb_sel       (wb_sel),
        .in_csr_addr     (csr_addr),
        .in_funct3       (funct3),
        .in_issue_seq    (issue_seq),
        .lsu_wb_req      (lsu_wb_req),
        .ex_valid        (ex_valid),
        .ex_fire         (ex_fire),
        .ex_is_ctrl      (ex_is_ctrl),
        .ex_is_exit      (ex_is_exit),
        .ex_is_call      (ex_is_call),
        .ex_is_ret       (ex_is_ret),
        .ex_active_mask  (ex_active_mask),
        .ex_next_pc      (ex_next_pc),
        .ex_rd           (ex_rd),
        .ex_rd_we        (ex_rd_we),
        .ex_wb_data      (ex_wb_data),
        .ex_commit_valid (ex_commit_valid),
        .ex_commit_pc    (ex_commit_pc),
        .ex_commit_inst  (ex_commit_inst),
        .ex_commit_seq   (ex_commit_seq)
    );

    lsu #(
        .NUM_THREADS (NUM_THREADS)
    ) u_lsu (
        .clk              (clk),
        .rst_n            (rst_n),
        .issue_lsu_fire   (issue_lsu_fire),
        .in_pc            (pc),
        .in_inst          (inst),
        .in_active_mask   (active_mask),
        .in_rs1_data      (rs1_data),
        .in_rs2_data      (rs2_data),
        .in_imm           (imm),
        .in_is_store      (is_store),
        .in_funct3        (funct3),
        .in_rd            (rd),
        .in_rd_we         (rd_we),
        .in_issue_seq     (issue_seq),
        .mem_req_valid    (mem_req_valid),
        .mem_req_ready    (mem_req_ready),
        .mem_req_tag      (mem_req_tag),
        .mem_req_we       (mem_req_we),
        .mem_req_mask     (mem_req_mask),
        .mem_req_addr     (mem_req_addr),
        .mem_req_wdata    (mem_req_wdata),
        .mem_req_wstrb    (mem_req_wstrb),
        .mem_resp_valid   (mem_resp_valid),
        .mem_resp_ready   (mem_resp_ready),
        .mem_resp_tag     (mem_resp_tag),
        .mem_resp_rdata   (mem_resp_rdata),
        .lsu_busy         (lsu_busy),
        .lsu_wb_req       (lsu_wb_req),
        .lsu_rd           (lsu_rd),
        .lsu_load_data    (lsu_load_data),
        .lsu_commit_valid (lsu_commit_valid),
        .lsu_commit_pc    (lsu_commit_pc),
        .lsu_commit_inst  (lsu_commit_inst),
        .lsu_commit_seq   (lsu_commit_seq)
    );

    writeback #(
        .NUM_THREADS (NUM_THREADS)
    ) u_writeback (
        .clk              (clk),
        .rst_n            (rst_n),
        .rs1              (rs1),
        .rs2              (rs2),
        .rs1_data         (rs1_data),
        .rs2_data         (rs2_data),
        .lsu_wb_req       (lsu_wb_req),
        .lsu_rd           (lsu_rd),
        .lsu_load_data    (lsu_load_data),
        .lsu_commit_valid (lsu_commit_valid),
        .ex_fire          (ex_fire),
        .ex_rd            (ex_rd),
        .ex_rd_we         (ex_rd_we),
        .ex_wb_data       (ex_wb_data),
        .ex_commit_valid  (ex_commit_valid),
        .sb_wb_valid      (sb_wb_valid),
        .sb_wb_rd         (sb_wb_rd),
        .ex_commit_rd     (ex_commit_rd),
        .ex_commit_wdata  (ex_commit_wdata),
        .lsu_commit_rd    (lsu_commit_rd),
        .lsu_commit_wdata (lsu_commit_wdata)
    );
endmodule
