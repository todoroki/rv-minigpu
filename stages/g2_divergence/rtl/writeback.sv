module writeback #(
    parameter int NUM_THREADS = 4,
    parameter int NUM_WARPS   = 1
) (
    input  logic                   clk,
    input  logic                   rst_n,
    input  logic                   any_eligible,
    input  logic [NUM_THREADS-1:0] active_mask,
    input  logic                   is_exit,
    input  logic [4:0]             rs1,
    input  logic [4:0]             rs2,
    input  logic [4:0]             rd,
    input  logic                   rd_we,
    input  logic [1:0]             wb_sel,
    input  logic [11:0]            csr_addr,
    input  logic [31:0]            alu_result   [NUM_THREADS],
    input  logic [31:0]            load_data    [NUM_THREADS],
    input  logic [31:0]            pc_plus_4,
    output logic [31:0]            rs1_data     [NUM_THREADS],
    output logic [31:0]            rs2_data     [NUM_THREADS],
    output logic [4:0]             commit_rd    [NUM_THREADS],
    output logic [31:0]            commit_wdata [NUM_THREADS]
);
    logic [31:0] regs [NUM_THREADS][31:1];

    for (genvar t = 0; t < NUM_THREADS; t++) begin : gen_lane
        logic [31:0] csr_rdata;
        logic [31:0] wb_data;
        logic        lane_we;

        always_comb begin
            unique case (csr_addr)
                12'hCC0: csr_rdata = 32'(t);           // tid
                12'hCC1: csr_rdata = 32'd0;            // wid
                12'hCC2: csr_rdata = 32'(NUM_THREADS); // num_threads
                12'hCC3: csr_rdata = 32'(NUM_WARPS);   // num_warps
                default: csr_rdata = 32'd0;
            endcase
        end

        always_comb begin
            unique case (wb_sel)
                2'd0:    wb_data = alu_result[t];
                2'd1:    wb_data = load_data[t];
                2'd2:    wb_data = pc_plus_4;
                2'd3:    wb_data = csr_rdata;
                default: wb_data = 32'd0;
            endcase
        end

        assign lane_we = any_eligible && active_mask[t] && !is_exit && rd_we && (rd != 5'd0);

        assign rs1_data[t] = (rs1 == 5'd0) ? 32'd0 : regs[t][rs1];
        assign rs2_data[t] = (rs2 == 5'd0) ? 32'd0 : regs[t][rs2];

        assign commit_rd[t]    = lane_we ? rd : 5'd0;
        assign commit_wdata[t] = lane_we ? wb_data : 32'd0;

        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                for (int i = 1; i < 32; i++) begin
                    regs[t][i] <= 32'd0;
                end
            end else if (lane_we) begin
                regs[t][rd] <= wb_data;
            end
        end
    end
endmodule
