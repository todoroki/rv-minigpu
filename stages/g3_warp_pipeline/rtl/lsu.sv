module lsu #(
    parameter int NUM_THREADS = 4
) (
    input  logic                   clk,
    input  logic                   rst_n,
    // Issue -> LSU
    input  logic                   issue_lsu_fire,
    input  logic [31:0]            in_pc,
    input  logic [31:0]            in_inst,
    input  logic [NUM_THREADS-1:0] in_active_mask,
    input  logic [31:0]            in_rs1_data [NUM_THREADS],
    input  logic [31:0]            in_rs2_data [NUM_THREADS],
    input  logic [31:0]            in_imm,
    input  logic                   in_is_store,
    input  logic [2:0]             in_funct3,
    input  logic [4:0]             in_rd,
    input  logic                   in_rd_we,
    input  logic [31:0]            in_issue_seq,
    // External valid/ready memory interface (1 outstanding txn)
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
    // Status & WB / Commit outputs
    output logic                   lsu_busy,
    output logic                   lsu_wb_req,
    output logic [4:0]             lsu_rd,
    output logic [31:0]            lsu_load_data    [NUM_THREADS],
    output logic [NUM_THREADS-1:0] lsu_commit_valid,
    output logic [31:0]            lsu_commit_pc,
    output logic [31:0]            lsu_commit_inst,
    output logic [31:0]            lsu_commit_seq
);
    logic                   req_sent;
    logic [31:0]            r_pc, r_inst, r_seq;
    logic [NUM_THREADS-1:0] r_mask;
    logic                   r_we, r_rd_we;
    logic [2:0]             r_funct3;
    logic [4:0]             r_rd;
    logic [31:0]            r_addr  [NUM_THREADS];
    logic [31:0]            r_wdata [NUM_THREADS];
    logic [3:0]             r_wstrb [NUM_THREADS];
    logic [1:0]             r_byte_off [NUM_THREADS];

    // Unused tag check in G3 (single warp, tag=0)
    wire _unused_tag = &{1'b0, mem_resp_tag};

    logic lsu_resp_fire;
    assign mem_req_valid  = lsu_busy && !req_sent;
    assign mem_req_tag    = 4'd0;
    assign mem_req_we     = r_we;
    assign mem_req_mask   = r_mask;
    assign mem_req_addr   = r_addr;
    assign mem_req_wdata  = r_wdata;
    assign mem_req_wstrb  = r_wstrb;

    assign mem_resp_ready = 1'b1;
    assign lsu_resp_fire  = lsu_busy && mem_resp_valid && mem_resp_ready;

    assign lsu_wb_req       = lsu_resp_fire && r_rd_we && (r_rd != 5'd0);
    assign lsu_rd           = r_rd;
    assign lsu_commit_valid = lsu_resp_fire ? r_mask : '0;
    assign lsu_commit_pc    = r_pc;
    assign lsu_commit_inst  = r_inst;
    assign lsu_commit_seq   = r_seq;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lsu_busy <= 1'b0;
            req_sent <= 1'b0;
            r_pc     <= 32'd0;
            r_inst   <= 32'd0;
            r_seq    <= 32'd0;
            r_mask   <= '0;
            r_we     <= 1'b0;
            r_rd_we  <= 1'b0;
            r_funct3 <= 3'd0;
            r_rd     <= 5'd0;
            for (int t = 0; t < NUM_THREADS; t++) begin
                r_addr[t]     <= 32'd0;
                r_wdata[t]    <= 32'd0;
                r_wstrb[t]    <= 4'd0;
                r_byte_off[t] <= 2'd0;
            end
        end else begin
            if (issue_lsu_fire) begin
                lsu_busy <= 1'b1;
                req_sent <= 1'b0;
                r_pc     <= in_pc;
                r_inst   <= in_inst;
                r_seq    <= in_issue_seq;
                r_mask   <= in_active_mask;
                r_we     <= in_is_store;
                r_rd_we  <= in_rd_we;
                r_funct3 <= in_funct3;
                r_rd     <= in_rd;
                for (int t = 0; t < NUM_THREADS; t++) begin
                    logic [31:0] ea;
                    logic [1:0]  boff;
                    ea   = in_rs1_data[t] + in_imm;
                    boff = ea[1:0];
                    r_byte_off[t] <= boff;
                    if (in_active_mask[t]) begin
                        r_addr[t] <= {ea[31:2], 2'b00};
                        if (in_is_store) begin
                            unique case (in_funct3)
                                3'h0: begin // SB
                                    r_wstrb[t] <= 4'b0001 << boff;
                                    r_wdata[t] <= {24'd0, in_rs2_data[t][7:0]} << (8 * boff);
                                end
                                3'h1: begin // SH
                                    r_wstrb[t] <= 4'b0011 << boff;
                                    r_wdata[t] <= {16'd0, in_rs2_data[t][15:0]} << (8 * boff);
                                end
                                3'h2: begin // SW
                                    r_wstrb[t] <= 4'b1111;
                                    r_wdata[t] <= in_rs2_data[t];
                                end
                                default: begin
                                    r_wstrb[t] <= 4'b0000;
                                    r_wdata[t] <= 32'd0;
                                end
                            endcase
                        end else begin
                            r_wstrb[t] <= 4'b0000;
                            r_wdata[t] <= 32'd0;
                        end
                    end else begin
                        r_addr[t]  <= 32'd0;
                        r_wstrb[t] <= 4'b0000;
                        r_wdata[t] <= 32'd0;
                    end
                end
            end else if (lsu_busy) begin
                if (mem_req_valid && mem_req_ready) begin
                    req_sent <= 1'b1;
                end
                if (lsu_resp_fire) begin
                    lsu_busy <= 1'b0;
                    req_sent <= 1'b0;
                end
            end
        end
    end

    for (genvar t = 0; t < NUM_THREADS; t++) begin : gen_load_extract
        logic [15:0] shifted_rdata;
        assign shifted_rdata = 16'(mem_resp_rdata[t] >> (8 * r_byte_off[t]));

        always_comb begin
            lsu_load_data[t] = 32'd0;
            if (lsu_resp_fire && !r_we && r_mask[t]) begin
                unique case (r_funct3)
                    3'h0:    lsu_load_data[t] = {{24{shifted_rdata[7]}}, shifted_rdata[7:0]};   // LB
                    3'h1:    lsu_load_data[t] = {{16{shifted_rdata[15]}}, shifted_rdata[15:0]}; // LH
                    3'h2:    lsu_load_data[t] = mem_resp_rdata[t];                              // LW
                    3'h4:    lsu_load_data[t] = {24'd0, shifted_rdata[7:0]};                    // LBU
                    3'h5:    lsu_load_data[t] = {16'd0, shifted_rdata[15:0]};                   // LHU
                    default: lsu_load_data[t] = 32'd0;
                endcase
            end
        end
    end
endmodule
