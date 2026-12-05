module writeback #(
    parameter int NUM_THREADS = 4
) (
    input  logic                   clk,
    input  logic                   rst_n,
    // RegFile read ports (Issue stage)
    input  logic [4:0]             rs1,
    input  logic [4:0]             rs2,
    output logic [31:0]            rs1_data [NUM_THREADS],
    output logic [31:0]            rs2_data [NUM_THREADS],
    // LSU Load WB (priority 1)
    input  logic                   lsu_wb_req,
    input  logic [4:0]             lsu_rd,
    input  logic [31:0]            lsu_load_data [NUM_THREADS],
    input  logic [NUM_THREADS-1:0] lsu_commit_valid,
    // EX WB (priority 2, gated by ex_fire)
    input  logic                   ex_fire,
    input  logic [4:0]             ex_rd,
    input  logic                   ex_rd_we,
    input  logic [31:0]            ex_wb_data [NUM_THREADS],
    input  logic [NUM_THREADS-1:0] ex_commit_valid,
    // Scoreboard release
    output logic                   sb_wb_valid,
    output logic [4:0]             sb_wb_rd,
    // Commit data outputs (masked per lane)
    output logic [4:0]             ex_commit_rd     [NUM_THREADS],
    output logic [31:0]            ex_commit_wdata  [NUM_THREADS],
    output logic [4:0]             lsu_commit_rd    [NUM_THREADS],
    output logic [31:0]            lsu_commit_wdata [NUM_THREADS]
);
    logic [31:0] regs [NUM_THREADS][31:1];

    logic                   wb_en;
    logic [4:0]             wb_rd;
    logic [NUM_THREADS-1:0] wb_mask;

    always_comb begin
        if (lsu_wb_req) begin
            wb_en   = 1'b1;
            wb_rd   = lsu_rd;
            wb_mask = lsu_commit_valid;
        end else if (ex_fire && ex_rd_we && (ex_rd != 5'd0)) begin
            wb_en   = 1'b1;
            wb_rd   = ex_rd;
            wb_mask = ex_commit_valid;
        end else begin
            wb_en   = 1'b0;
            wb_rd   = 5'd0;
            wb_mask = '0;
        end
    end

    assign sb_wb_valid = wb_en;
    assign sb_wb_rd    = wb_rd;

    for (genvar t = 0; t < NUM_THREADS; t++) begin : gen_lane
        assign rs1_data[t] = (rs1 == 5'd0) ? 32'd0 : regs[t][rs1];
        assign rs2_data[t] = (rs2 == 5'd0) ? 32'd0 : regs[t][rs2];

        logic ex_lane_we;
        assign ex_lane_we = ex_commit_valid[t] && ex_rd_we && (ex_rd != 5'd0);
        assign ex_commit_rd[t]    = ex_lane_we ? ex_rd : 5'd0;
        assign ex_commit_wdata[t] = ex_lane_we ? ex_wb_data[t] : 32'd0;

        logic lsu_lane_we;
        assign lsu_lane_we = lsu_commit_valid[t] && lsu_wb_req;
        assign lsu_commit_rd[t]    = lsu_lane_we ? lsu_rd : 5'd0;
        assign lsu_commit_wdata[t] = lsu_lane_we ? lsu_load_data[t] : 32'd0;

        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                for (int i = 1; i < 32; i++) begin
                    regs[t][i] <= 32'd0;
                end
            end else if (wb_en && wb_mask[t] && (wb_rd != 5'd0)) begin
                regs[t][wb_rd] <= lsu_wb_req ? lsu_load_data[t] : ex_wb_data[t];
            end
        end
    end
endmodule
