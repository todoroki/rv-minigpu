module control_fsm (
    input  logic        clk,
    input  logic        rst_n,
    // IMEM valid/ready
    output logic        imem_req_valid,
    input  logic        imem_req_ready,
    output logic [31:0] imem_req_addr,
    input  logic        imem_resp_valid,
    output logic        imem_resp_ready,
    input  logic [31:0] imem_resp_rdata,
    // DMEM valid/ready
    output logic        dmem_req_valid,
    input  logic        dmem_req_ready,
    output logic        dmem_req_we,
    output logic [31:0] dmem_req_addr,
    output logic [31:0] dmem_req_wdata,
    output logic [3:0]  dmem_req_wstrb,
    input  logic        dmem_resp_valid,
    output logic        dmem_resp_ready,
    // Datapath connections
    output logic [31:0] ir,
    input  logic [4:0]  dec_rs1,
    input  logic [4:0]  dec_rs2,
    input  logic [4:0]  dec_rd,
    input  logic        dec_is_branch,
    input  logic        dec_is_load,
    input  logic        dec_is_store,
    input  logic        dec_is_exit,
    input  logic        dec_rd_we,
    input  logic [1:0]  dec_wb_sel,
    input  logic        dec_uses_rs1,
    input  logic        dec_uses_rs2,
    input  logic [31:0] rf_rs1_data,
    input  logic [31:0] rf_rs2_data,
    output logic [31:0] ex_pc,
    output logic [31:0] ex_reg_a,
    output logic [31:0] ex_reg_b,
    input  logic [31:0] ex_alu_result,
    input  logic [31:0] ex_next_pc,
    output logic [31:0] lsu_addr,
    output logic [31:0] lsu_wdata_in,
    input  logic [31:0] lsu_dmem_addr,
    input  logic [3:0]  lsu_dmem_wstrb,
    input  logic [31:0] lsu_dmem_wdata,
    input  logic [31:0] lsu_load_data,
    output logic        rf_we,
    output logic [4:0]  rf_rd,
    output logic [31:0] rf_wdata,
    // Commit & status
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
    typedef enum logic [2:0] {
        S_FETCH  = 3'd0,
        S_DECODE = 3'd1,
        S_EXEC   = 3'd2,
        S_MEM    = 3'd3,
        S_WB     = 3'd4,
        S_HALT   = 3'd5
    } state_t;

    state_t state;
    logic   req_sent;

    // Intermediate latches (prototypes of C3 pipeline registers)
    logic [31:0] pc, inst_pc, reg_a, reg_b, alu_out, mdr, next_pc_lat;

    // Suppress unused warnings on C3-forward-compat decode signals
    wire _unused_dec = &{1'b0, dec_rs1, dec_rs2, dec_uses_rs1, dec_uses_rs2};

    assign fsm_state = state;
    assign halted    = (state == S_HALT);
    assign ex_pc     = inst_pc;
    assign ex_reg_a  = reg_a;
    assign ex_reg_b  = reg_b;
    assign lsu_addr     = alu_out;
    assign lsu_wdata_in = reg_b;

    // FF-driven req_valid signals (no combinational dependency on req_ready)
    assign imem_req_valid  = (state == S_FETCH) && !req_sent;
    assign imem_req_addr   = pc;
    assign imem_resp_ready = 1'b1;

    assign dmem_req_valid  = (state == S_MEM) && !req_sent;
    assign dmem_req_we     = dec_is_store;
    assign dmem_req_addr   = lsu_dmem_addr;
    assign dmem_req_wdata  = lsu_dmem_wdata;
    assign dmem_req_wstrb  = lsu_dmem_wstrb;
    assign dmem_resp_ready = 1'b1;

    // Writeback mux
    logic [31:0] wb_data;
    always_comb begin
        unique case (dec_wb_sel)
            2'd0:    wb_data = alu_out;
            2'd1:    wb_data = mdr;
            2'd2:    wb_data = inst_pc + 32'd4;
            default: wb_data = 32'd0;
        endcase
    end

    assign rf_we    = (state == S_WB) && dec_rd_we && (dec_rd != 5'd0);
    assign rf_rd    = dec_rd;
    assign rf_wdata = wb_data;

    // Commit outputs (sampled before posedge clk)
    always_comb begin
        commit_valid     = 1'b0;
        commit_pc        = inst_pc;
        commit_inst      = ir;
        commit_rd        = 5'd0;
        commit_wdata     = 32'd0;
        commit_mem_wstrb = 4'b0000;
        commit_mem_addr  = 32'd0;
        commit_mem_wdata = 32'd0;

        unique case (state)
            S_EXEC: begin
                if (dec_is_exit || dec_is_branch) begin
                    commit_valid = 1'b1;
                end
            end
            S_MEM: begin
                if (dec_is_store && dmem_resp_valid) begin
                    commit_valid     = 1'b1;
                    commit_mem_wstrb = lsu_dmem_wstrb;
                    commit_mem_addr  = lsu_dmem_addr;
                    commit_mem_wdata = lsu_dmem_wdata;
                end
            end
            S_WB: begin
                commit_valid = 1'b1;
                if (dec_rd_we && (dec_rd != 5'd0)) begin
                    commit_rd    = dec_rd;
                    commit_wdata = wb_data;
                end
            end
            default: begin
            end
        endcase
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= S_FETCH;
            req_sent    <= 1'b0;
            pc          <= 32'h0000_0000;
            inst_pc     <= 32'd0;
            ir          <= 32'd0;
            reg_a       <= 32'd0;
            reg_b       <= 32'd0;
            alu_out     <= 32'd0;
            mdr         <= 32'd0;
            next_pc_lat <= 32'd0;
        end else begin
            unique case (state)
                S_FETCH: begin
                    if (imem_req_valid && imem_req_ready) begin
                        req_sent <= 1'b1;
                    end
                    if (imem_resp_valid) begin
                        ir       <= imem_resp_rdata;
                        inst_pc  <= pc;
                        req_sent <= 1'b0;
                        state    <= S_DECODE;
                    end
                end

                S_DECODE: begin
                    reg_a <= rf_rs1_data;
                    reg_b <= rf_rs2_data;
                    state <= S_EXEC;
                end

                S_EXEC: begin
                    if (dec_is_exit) begin
                        state <= S_HALT;
                    end else if (dec_is_branch) begin
                        pc    <= ex_next_pc;
                        state <= S_FETCH;
                    end else if (dec_is_load || dec_is_store) begin
                        alu_out  <= ex_alu_result;
                        req_sent <= 1'b0;
                        state    <= S_MEM;
                    end else begin
                        alu_out     <= ex_alu_result;
                        next_pc_lat <= ex_next_pc;
                        state       <= S_WB;
                    end
                end

                S_MEM: begin
                    if (dmem_req_valid && dmem_req_ready) begin
                        req_sent <= 1'b1;
                    end
                    if (dmem_resp_valid) begin
                        req_sent <= 1'b0;
                        if (dec_is_store) begin
                            pc    <= inst_pc + 32'd4;
                            state <= S_FETCH;
                        end else begin
                            mdr         <= lsu_load_data;
                            next_pc_lat <= inst_pc + 32'd4;
                            state       <= S_WB;
                        end
                    end
                end

                S_WB: begin
                    pc    <= next_pc_lat;
                    state <= S_FETCH;
                end

                S_HALT: begin
                end

                default: begin
                    state <= S_HALT;
                end
            endcase
        end
    end
endmodule
