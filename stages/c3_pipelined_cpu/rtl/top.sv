module top (
    input  logic        clk,
    input  logic        rst_n,
    // Combinational IMEM (ideal I-cache, matching G3/G4)
    output logic [31:0] imem_addr,
    input  logic [31:0] imem_rdata,
    output logic        exit_in_pipe,
    // DMEM valid/ready interface (matching C2/G3)
    output logic        dmem_req_valid,
    input  logic        dmem_req_ready,
    output logic        dmem_req_we,
    output logic [31:0] dmem_req_addr,
    output logic [31:0] dmem_req_wdata,
    output logic [3:0]  dmem_req_wstrb,
    input  logic        dmem_resp_valid,
    output logic        dmem_resp_ready,
    input  logic [31:0] dmem_resp_rdata,
    // Commit & status outputs (unified at WB stage)
    output logic        commit_valid,
    output logic [31:0] commit_pc,
    output logic [31:0] commit_inst,
    output logic [4:0]  commit_rd,
    output logic [31:0] commit_wdata,
    output logic [3:0]  commit_mem_wstrb,
    output logic [31:0] commit_mem_addr,
    output logic [31:0] commit_mem_wdata,
    output logic        halted,
    // 0:RETIRED, 1:STALL_DMEM, 2:BUBBLE_LOAD_USE, 3:BUBBLE_FLUSH, 4:BUBBLE_INIT_DRAIN
    output logic [2:0]  pipe_state
);
    typedef enum logic [1:0] {
        BUBBLE_NONE       = 2'd0,
        BUBBLE_INIT_DRAIN = 2'd1,
        BUBBLE_LOAD_USE   = 2'd2,
        BUBBLE_FLUSH      = 2'd3
    } bubble_t;

    // PC & IF/ID
    logic [31:0] pc;
    logic        if_id_valid;
    bubble_t     if_id_bubble;
    logic [31:0] if_id_pc, if_id_inst;

    // ID decode & regfile
    logic [4:0]  id_rs1, id_rs2, id_rd;
    logic [2:0]  id_funct3;
    logic [31:0] id_imm;
    logic [3:0]  id_alu_op;
    logic [1:0]  id_alu_src_a, id_wb_sel, id_mem_size;
    logic        id_alu_src_b, id_uses_rs1, id_uses_rs2;
    logic        id_is_branch, id_is_jal, id_is_jalr, id_is_load, id_is_store, id_is_exit;
    logic        id_rd_we, id_mem_unsigned;
    logic [31:0] id_rs1_data, id_rs2_data;

    // ID/EX
    logic        id_ex_valid;
    bubble_t     id_ex_bubble;
    logic [31:0] id_ex_pc, id_ex_inst, id_ex_imm, id_ex_rs1_data, id_ex_rs2_data;
    logic [4:0]  id_ex_rs1, id_ex_rs2, id_ex_rd;
    logic [2:0]  id_ex_funct3;
    logic [3:0]  id_ex_alu_op;
    logic [1:0]  id_ex_alu_src_a, id_ex_wb_sel, id_ex_mem_size;
    logic        id_ex_alu_src_b, id_ex_uses_rs1, id_ex_uses_rs2;
    logic        id_ex_is_branch, id_ex_is_jal, id_ex_is_jalr;
    logic        id_ex_is_load, id_ex_is_store, id_ex_is_exit;
    logic        id_ex_rd_we, id_ex_mem_unsigned;

    // EX stage
    logic [1:0]  fwd_a_sel, fwd_b_sel;
    logic [31:0] ex_fwd_rs1, ex_fwd_rs2;
    logic [31:0] ex_alu_result, ex_pc_plus_4, ex_next_pc;
    logic        ex_branch_taken;
    wire _unused_ex = &{1'b0, ex_pc_plus_4};

    // EX/MEM
    logic        ex_mem_valid;
    bubble_t     ex_mem_bubble;
    logic [31:0] ex_mem_pc, ex_mem_inst, ex_mem_alu_out, ex_mem_rs2_data;
    logic [4:0]  ex_mem_rd;
    logic [1:0]  ex_mem_wb_sel, ex_mem_mem_size;
    logic        ex_mem_rd_we, ex_mem_is_load, ex_mem_is_store, ex_mem_is_exit, ex_mem_mem_unsigned;

    // MEM stage
    logic        mem_is_access, dmem_req_sent, mem_stall;
    logic [31:0] mem_dmem_addr, mem_dmem_wdata, mem_load_data;
    logic [3:0]  mem_dmem_wstrb;

    // MEM/WB
    logic        mem_wb_valid;
    bubble_t     mem_wb_bubble;
    logic [31:0] mem_wb_pc, mem_wb_inst, mem_wb_alu_out, mem_wb_load_data;
    logic [4:0]  mem_wb_rd;
    logic [1:0]  mem_wb_wb_sel;
    logic        mem_wb_rd_we, mem_wb_is_exit;
    logic [3:0]  mem_wb_wstrb;
    logic [31:0] mem_wb_mem_addr, mem_wb_mem_wdata;

    // Hazard & control
    logic        load_use_stall, ex_redirect;
    logic [31:0] ex_mem_fwd_data, wb_wdata;
    logic        wb_we_gated;

    assign imem_addr = pc;

    assign exit_in_pipe = (if_id_valid  && id_is_exit)     ||
                          (id_ex_valid  && id_ex_is_exit)  ||
                          (ex_mem_valid && ex_mem_is_exit) ||
                          (mem_wb_valid && mem_wb_is_exit);

    // ID stage
    decode u_decode (
        .inst         (if_id_inst),
        .rs1          (id_rs1),
        .rs2          (id_rs2),
        .rd           (id_rd),
        .funct3       (id_funct3),
        .imm          (id_imm),
        .alu_op       (id_alu_op),
        .alu_src_a    (id_alu_src_a),
        .alu_src_b    (id_alu_src_b),
        .uses_rs1     (id_uses_rs1),
        .uses_rs2     (id_uses_rs2),
        .is_branch    (id_is_branch),
        .is_jal       (id_is_jal),
        .is_jalr      (id_is_jalr),
        .is_load      (id_is_load),
        .is_store     (id_is_store),
        .is_exit      (id_is_exit),
        .rd_we        (id_rd_we),
        .wb_sel       (id_wb_sel),
        .mem_size     (id_mem_size),
        .mem_unsigned (id_mem_unsigned)
    );

    assign wb_we_gated = mem_wb_valid && mem_wb_rd_we && (mem_wb_rd != 5'd0) && !mem_stall;

    always_comb begin
        unique case (mem_wb_wb_sel)
            2'd0:    wb_wdata = mem_wb_alu_out;
            2'd1:    wb_wdata = mem_wb_load_data;
            2'd2:    wb_wdata = mem_wb_pc + 32'd4;
            default: wb_wdata = 32'd0;
        endcase
    end

    regfile u_regfile (
        .clk      (clk),
        .rst_n    (rst_n),
        .rs1      (id_rs1),
        .rs2      (id_rs2),
        .rs1_data (id_rs1_data),
        .rs2_data (id_rs2_data),
        .we       (wb_we_gated),
        .rd       (mem_wb_rd),
        .wdata    (wb_wdata)
    );

    // EX stage: forwarding & execution (ex_fwd_rs1/rs2 feed ALU, Branch, JALR, and EX/MEM store data)
    forwarding u_forwarding (
        .id_ex_rs1      (id_ex_rs1),
        .id_ex_rs2      (id_ex_rs2),
        .id_ex_uses_rs1 (id_ex_uses_rs1),
        .id_ex_uses_rs2 (id_ex_uses_rs2),
        .ex_mem_valid   (ex_mem_valid),
        .ex_mem_rd_we   (ex_mem_rd_we),
        .ex_mem_is_load (ex_mem_is_load),
        .ex_mem_rd      (ex_mem_rd),
        .mem_wb_valid   (mem_wb_valid),
        .mem_wb_rd_we   (mem_wb_rd_we),
        .mem_wb_rd      (mem_wb_rd),
        .fwd_a_sel      (fwd_a_sel),
        .fwd_b_sel      (fwd_b_sel)
    );

    assign ex_mem_fwd_data = (ex_mem_wb_sel == 2'd2) ? (ex_mem_pc + 32'd4) : ex_mem_alu_out;

    always_comb begin
        unique case (fwd_a_sel)
            2'd1:    ex_fwd_rs1 = ex_mem_fwd_data;
            2'd2:    ex_fwd_rs1 = wb_wdata;
            default: ex_fwd_rs1 = id_ex_rs1_data;
        endcase

        unique case (fwd_b_sel)
            2'd1:    ex_fwd_rs2 = ex_mem_fwd_data;
            2'd2:    ex_fwd_rs2 = wb_wdata;
            default: ex_fwd_rs2 = id_ex_rs2_data;
        endcase
    end

    execute u_execute (
        .pc           (id_ex_pc),
        .rs1_data     (ex_fwd_rs1),
        .rs2_data     (ex_fwd_rs2),
        .imm          (id_ex_imm),
        .alu_op       (id_ex_alu_op),
        .alu_src_a    (id_ex_alu_src_a),
        .alu_src_b    (id_ex_alu_src_b),
        .is_branch    (id_ex_is_branch),
        .is_jal       (id_ex_is_jal),
        .is_jalr      (id_ex_is_jalr),
        .funct3       (id_ex_funct3),
        .alu_result   (ex_alu_result),
        .pc_plus_4    (ex_pc_plus_4),
        .branch_taken (ex_branch_taken),
        .next_pc      (ex_next_pc)
    );

    hazard u_hazard (
        .id_ex_valid     (id_ex_valid),
        .id_ex_is_load   (id_ex_is_load),
        .id_ex_rd        (id_ex_rd),
        .id_uses_rs1     (id_uses_rs1 && if_id_valid),
        .id_uses_rs2     (id_uses_rs2 && if_id_valid),
        .id_rs1          (id_rs1),
        .id_rs2          (id_rs2),
        .ex_branch_taken (ex_branch_taken),
        .id_ex_is_jal    (id_ex_is_jal),
        .id_ex_is_jalr   (id_ex_is_jalr),
        .load_use_stall  (load_use_stall),
        .ex_redirect     (ex_redirect)
    );

    // MEM stage
    lsu u_lsu (
        .addr         (ex_mem_alu_out),
        .wdata_in     (ex_mem_rs2_data),
        .is_load      (ex_mem_valid && ex_mem_is_load),
        .is_store     (ex_mem_valid && ex_mem_is_store),
        .mem_size     (ex_mem_mem_size),
        .mem_unsigned (ex_mem_mem_unsigned),
        .dmem_addr    (mem_dmem_addr),
        .dmem_wstrb   (mem_dmem_wstrb),
        .dmem_wdata   (mem_dmem_wdata),
        .dmem_rdata   (dmem_resp_rdata),
        .load_data    (mem_load_data)
    );

    assign mem_is_access   = ex_mem_valid && (ex_mem_is_load || ex_mem_is_store);
    assign dmem_req_valid  = mem_is_access && !dmem_req_sent;
    assign dmem_req_we     = ex_mem_is_store;
    assign dmem_req_addr   = mem_dmem_addr;
    assign dmem_req_wdata  = mem_dmem_wdata;
    assign dmem_req_wstrb  = mem_dmem_wstrb;
    assign dmem_resp_ready = 1'b1;
    assign mem_stall       = mem_is_access && !dmem_resp_valid;

    // Pipeline registers with strict priority:
    // 1. mem_stall -> freeze all stages
    // 2. ex_redirect -> redirect PC, flush IF/ID & ID/EX
    // 3. load_use_stall -> hold PC & IF/ID, bubble ID/EX
    // 4. normal advance
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc                  <= 32'h0000_0000;
            if_id_valid         <= 1'b0;
            if_id_bubble        <= BUBBLE_INIT_DRAIN;
            if_id_pc            <= 32'd0;
            if_id_inst          <= 32'd0;

            id_ex_valid         <= 1'b0;
            id_ex_bubble        <= BUBBLE_INIT_DRAIN;
            id_ex_pc            <= 32'd0;
            id_ex_inst          <= 32'd0;
            id_ex_imm           <= 32'd0;
            id_ex_rs1_data      <= 32'd0;
            id_ex_rs2_data      <= 32'd0;
            id_ex_rs1           <= 5'd0;
            id_ex_rs2           <= 5'd0;
            id_ex_rd            <= 5'd0;
            id_ex_funct3        <= 3'd0;
            id_ex_alu_op        <= 4'd0;
            id_ex_alu_src_a     <= 2'd0;
            id_ex_wb_sel        <= 2'd0;
            id_ex_mem_size      <= 2'd0;
            id_ex_alu_src_b     <= 1'b0;
            id_ex_uses_rs1      <= 1'b0;
            id_ex_uses_rs2      <= 1'b0;
            id_ex_is_branch     <= 1'b0;
            id_ex_is_jal        <= 1'b0;
            id_ex_is_jalr       <= 1'b0;
            id_ex_is_load       <= 1'b0;
            id_ex_is_store      <= 1'b0;
            id_ex_is_exit       <= 1'b0;
            id_ex_rd_we         <= 1'b0;
            id_ex_mem_unsigned  <= 1'b0;

            ex_mem_valid        <= 1'b0;
            ex_mem_bubble       <= BUBBLE_INIT_DRAIN;
            ex_mem_pc           <= 32'd0;
            ex_mem_inst         <= 32'd0;
            ex_mem_alu_out      <= 32'd0;
            ex_mem_rs2_data     <= 32'd0;
            ex_mem_rd           <= 5'd0;
            ex_mem_wb_sel       <= 2'd0;
            ex_mem_mem_size     <= 2'd0;
            ex_mem_rd_we        <= 1'b0;
            ex_mem_is_load      <= 1'b0;
            ex_mem_is_store     <= 1'b0;
            ex_mem_is_exit      <= 1'b0;
            ex_mem_mem_unsigned <= 1'b0;

            dmem_req_sent       <= 1'b0;

            mem_wb_valid        <= 1'b0;
            mem_wb_bubble       <= BUBBLE_INIT_DRAIN;
            mem_wb_pc           <= 32'd0;
            mem_wb_inst         <= 32'd0;
            mem_wb_alu_out      <= 32'd0;
            mem_wb_load_data    <= 32'd0;
            mem_wb_rd           <= 5'd0;
            mem_wb_wb_sel       <= 2'd0;
            mem_wb_rd_we        <= 1'b0;
            mem_wb_is_exit      <= 1'b0;
            mem_wb_wstrb        <= 4'd0;
            mem_wb_mem_addr     <= 32'd0;
            mem_wb_mem_wdata    <= 32'd0;

            halted              <= 1'b0;
        end else begin
            // DMEM request handshake tracking
            if (mem_stall) begin
                if (dmem_req_valid && dmem_req_ready) begin
                    dmem_req_sent <= 1'b1;
                end
            end else begin
                dmem_req_sent <= 1'b0;
            end

            if (!mem_stall && !halted) begin
                // WB stage halt
                if (mem_wb_valid && mem_wb_is_exit) begin
                    halted <= 1'b1;
                end

                // MEM -> WB
                mem_wb_valid     <= ex_mem_valid;
                mem_wb_bubble    <= ex_mem_bubble;
                mem_wb_pc        <= ex_mem_pc;
                mem_wb_inst      <= ex_mem_inst;
                mem_wb_alu_out   <= ex_mem_alu_out;
                mem_wb_load_data <= mem_load_data;
                mem_wb_rd        <= ex_mem_rd;
                mem_wb_wb_sel    <= ex_mem_wb_sel;
                mem_wb_rd_we     <= ex_mem_rd_we;
                mem_wb_is_exit   <= ex_mem_is_exit;
                mem_wb_wstrb     <= mem_dmem_wstrb;
                mem_wb_mem_addr  <= (mem_dmem_wstrb != 4'b0000) ? mem_dmem_addr : 32'd0;
                mem_wb_mem_wdata <= (mem_dmem_wstrb != 4'b0000) ? mem_dmem_wdata : 32'd0;

                // EX -> MEM
                ex_mem_valid        <= id_ex_valid;
                ex_mem_bubble       <= id_ex_bubble;
                ex_mem_pc           <= id_ex_pc;
                ex_mem_inst         <= id_ex_inst;
                ex_mem_alu_out      <= ex_alu_result;
                ex_mem_rs2_data     <= ex_fwd_rs2;
                ex_mem_rd           <= id_ex_rd;
                ex_mem_wb_sel       <= id_ex_wb_sel;
                ex_mem_mem_size     <= id_ex_mem_size;
                ex_mem_rd_we        <= id_ex_rd_we;
                ex_mem_is_load      <= id_ex_is_load;
                ex_mem_is_store     <= id_ex_is_store;
                ex_mem_is_exit      <= id_ex_is_exit;
                ex_mem_mem_unsigned <= id_ex_mem_unsigned;

                // IF & ID updates (ex_redirect > load_use_stall > normal)
                if (ex_redirect) begin
                    pc           <= ex_next_pc;
                    if_id_valid  <= 1'b0;
                    if_id_bubble <= BUBBLE_FLUSH;
                    id_ex_valid  <= 1'b0;
                    id_ex_bubble <= BUBBLE_FLUSH;
                end else if (load_use_stall) begin
                    id_ex_valid  <= 1'b0;
                    id_ex_bubble <= BUBBLE_LOAD_USE;
                end else begin
                    if (exit_in_pipe) begin
                        if_id_valid  <= 1'b0;
                        if_id_bubble <= BUBBLE_INIT_DRAIN;
                    end else begin
                        pc           <= pc + 32'd4;
                        if_id_valid  <= 1'b1;
                        if_id_bubble <= BUBBLE_NONE;
                        if_id_pc     <= pc;
                        if_id_inst   <= imem_rdata;
                    end

                    id_ex_valid        <= if_id_valid;
                    id_ex_bubble       <= if_id_bubble;
                    id_ex_pc           <= if_id_pc;
                    id_ex_inst         <= if_id_inst;
                    id_ex_imm          <= id_imm;
                    id_ex_rs1_data     <= id_rs1_data;
                    id_ex_rs2_data     <= id_rs2_data;
                    id_ex_rs1          <= id_rs1;
                    id_ex_rs2          <= id_rs2;
                    id_ex_rd           <= id_rd;
                    id_ex_funct3       <= id_funct3;
                    id_ex_alu_op       <= id_alu_op;
                    id_ex_alu_src_a    <= id_alu_src_a;
                    id_ex_wb_sel       <= id_wb_sel;
                    id_ex_mem_size     <= id_mem_size;
                    id_ex_alu_src_b    <= id_alu_src_b;
                    id_ex_uses_rs1     <= id_uses_rs1;
                    id_ex_uses_rs2     <= id_uses_rs2;
                    id_ex_is_branch    <= id_is_branch;
                    id_ex_is_jal       <= id_is_jal;
                    id_ex_is_jalr      <= id_is_jalr;
                    id_ex_is_load      <= id_is_load;
                    id_ex_is_store     <= id_is_store;
                    id_ex_is_exit      <= id_is_exit;
                    id_ex_rd_we        <= id_rd_we;
                    id_ex_mem_unsigned <= id_mem_unsigned;
                end
            end
        end
    end

    // Unified WB commit outputs
    assign commit_valid     = rst_n && !halted && mem_wb_valid && !mem_stall;
    assign commit_pc        = mem_wb_pc;
    assign commit_inst      = mem_wb_inst;
    assign commit_rd        = (mem_wb_rd_we && (mem_wb_rd != 5'd0)) ? mem_wb_rd : 5'd0;
    assign commit_wdata     = (mem_wb_rd_we && (mem_wb_rd != 5'd0)) ? wb_wdata : 32'd0;
    assign commit_mem_wstrb = mem_wb_wstrb;
    assign commit_mem_addr  = mem_wb_mem_addr;
    assign commit_mem_wdata = mem_wb_mem_wdata;

    // Exclusive cycle classification
    always_comb begin
        if (mem_stall) begin
            pipe_state = 3'd1; // STALL_DMEM
        end else if (mem_wb_valid) begin
            pipe_state = 3'd0; // RETIRED
        end else if (mem_wb_bubble == BUBBLE_LOAD_USE) begin
            pipe_state = 3'd2; // BUBBLE_LOAD_USE
        end else if (mem_wb_bubble == BUBBLE_FLUSH) begin
            pipe_state = 3'd3; // BUBBLE_FLUSH
        end else begin
            pipe_state = 3'd4; // BUBBLE_INIT_DRAIN
        end
    end
endmodule
